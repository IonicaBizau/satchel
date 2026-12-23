import Foundation
import CommonCrypto

public enum BackupCryptoError: LocalizedError {
    case wrongPassword, missingKey, damaged(String)
    public var errorDescription: String? {
        switch self {
        case .wrongPassword: "That password doesn’t unlock this backup."
        case .missingKey: "This file is protected with a key that isn’t in the backup."
        case .damaged(let what): "The backup’s \(what) is damaged or in an unknown format."
        }
    }
}

public enum Crypto {
    public static func pbkdf2(password: Data, salt: Data, rounds: Int, sha256: Bool) -> Data {
        var out = Data(count: 32)
        out.withUnsafeMutableBytes { o in
            password.withUnsafeBytes { p in
                salt.withUnsafeBytes { s in
                    _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.bindMemory(to: CChar.self).baseAddress, password.count,
                                             s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                             CCPseudoRandomAlgorithm(sha256 ? kCCPRFHmacAlgSHA256 : kCCPRFHmacAlgSHA1),
                                             UInt32(rounds), o.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        return out
    }

    /// RFC 3394 unwrap; nil when the integrity check fails (i.e. a wrong key).
    public static func unwrap(_ wrapped: Data, with key: Data) -> Data? {
        guard wrapped.count >= 24, wrapped.count % 8 == 0 else { return nil }
        var size = wrapped.count - 8
        var out = Data(count: size)
        let ok = out.withUnsafeMutableBytes { o in wrapped.withUnsafeBytes { w in key.withUnsafeBytes { k in
            CCSymmetricKeyUnwrap(CCWrappingAlgorithm(kCCWRAPAES), CCrfc3394_iv, CCrfc3394_ivLen,
                                 k.bindMemory(to: UInt8.self).baseAddress, key.count,
                                 w.bindMemory(to: UInt8.self).baseAddress, wrapped.count,
                                 o.bindMemory(to: UInt8.self).baseAddress, &size)
        } } }
        return ok == kCCSuccess ? out : nil
    }

    public static func wrap(_ plain: Data, with key: Data) -> Data {
        var size = plain.count + 8
        var out = Data(count: size)
        out.withUnsafeMutableBytes { o in plain.withUnsafeBytes { w in key.withUnsafeBytes { k in
            _ = CCSymmetricKeyWrap(CCWrappingAlgorithm(kCCWRAPAES), CCrfc3394_iv, CCrfc3394_ivLen,
                                   k.bindMemory(to: UInt8.self).baseAddress, key.count,
                                   w.bindMemory(to: UInt8.self).baseAddress, plain.count,
                                   o.bindMemory(to: UInt8.self).baseAddress, &size)
        } } }
        return out
    }

    /// Streams AES-256-CBC (zero IV) so multi-gigabyte videos never sit in memory.
    public static func cbc(encrypt: Bool, from source: URL, to target: URL, key: Data, size: Int64?) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var cryptor: CCCryptorRef?
        let made = key.withUnsafeBytes {
            CCCryptorCreate(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(encrypt ? kCCOptionPKCS7Padding : 0), $0.baseAddress, key.count, nil, &cryptor)
        }
        guard made == kCCSuccess, let cryptor else { throw BackupCryptoError.damaged("file key") }
        defer { CCCryptorRelease(cryptor) }
        let chunk = 1 << 20
        var buffer = Data(count: chunk + kCCBlockSizeAES128)
        let capacity = buffer.count
        while let data = try autoreleasepool(invoking: { try input.read(upToCount: chunk) }), !data.isEmpty {
            var moved = 0
            let status = buffer.withUnsafeMutableBytes { b in data.withUnsafeBytes {
                CCCryptorUpdate(cryptor, $0.baseAddress, data.count, b.baseAddress, capacity, &moved)
            } }
            guard status == kCCSuccess else { throw BackupCryptoError.damaged("file") }
            try output.write(contentsOf: buffer.prefix(moved))
        }
        if encrypt {
            var moved = 0
            _ = buffer.withUnsafeMutableBytes { CCCryptorFinal(cryptor, $0.baseAddress, capacity, &moved) }
            try output.write(contentsOf: buffer.prefix(moved))
        } else if let size {
            // The recorded size is authoritative; it also drops the padding.
            if Int64(try output.offset()) > size { try output.truncate(atOffset: UInt64(size)) }
        } else {
            let end = try output.offset()
            let check = try FileHandle(forReadingFrom: target)
            defer { try? check.close() }
            if end >= 16 {
                try check.seek(toOffset: end - 1)
                if let pad = try check.read(upToCount: 1)?.first, (1...16).contains(pad) { try output.truncate(atOffset: end - UInt64(pad)) }
            }
        }
    }
}

/// The set of class keys protecting an encrypted backup.
public struct Keybag: Sendable {
    struct ClassKey { var id: UInt32 = 0; var wrap: UInt32 = 0; var wrapped = Data() }
    private var header: [String: Data] = [:]
    private var classes: [ClassKey] = []
    private var keys: [UInt32: Data] = [:]

    public init(_ blob: Data) throws {
        let bytes = [UInt8](blob)
        var i = 0, current: ClassKey?, seenUUID = false
        while i + 8 <= bytes.count {
            let tag = String(decoding: bytes[i..<i+4], as: UTF8.self)
            let length = Int(Self.big(bytes[i+4..<i+8]))
            i += 8
            guard length <= bytes.count - i else { throw BackupCryptoError.damaged("keybag") }
            let value = Data(bytes[i..<i+length]); i += length
            if tag == "UUID" {
                if seenUUID { if let current { classes.append(current) }; current = ClassKey() }
                seenUUID = true
            } else if current != nil {
                switch tag {
                case "CLAS": current!.id = Self.big(value)
                case "WRAP": current!.wrap = Self.big(value)
                case "WPKY": current!.wrapped = value
                default: break
                }
            } else { header[tag] = value }
        }
        if let current { classes.append(current) }
        guard header["SALT"] != nil, header["ITER"] != nil, !classes.isEmpty else { throw BackupCryptoError.damaged("keybag") }
    }

    static func big<C: Collection>(_ b: C) -> UInt32 where C.Element == UInt8 { b.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }

    /// Deliberately slow (about ten million rounds on real devices): call off the main thread.
    public mutating func unlock(password: String) throws {
        var secret = Data(password.utf8)
        if let salt = header["DPSL"], let rounds = header["DPIC"] {
            secret = Crypto.pbkdf2(password: secret, salt: salt, rounds: Int(Self.big(rounds)), sha256: true)
        }
        let master = Crypto.pbkdf2(password: secret, salt: header["SALT"]!, rounds: Int(Self.big(header["ITER"]!)), sha256: false)
        var opened: [UInt32: Data] = [:]
        for c in classes where c.wrap & 2 != 0 && !c.wrapped.isEmpty {
            guard let key = Crypto.unwrap(c.wrapped, with: master) else { throw BackupCryptoError.wrongPassword }
            opened[c.id] = key
        }
        guard !opened.isEmpty else { throw BackupCryptoError.damaged("keybag") }
        keys = opened
    }

    /// `blob` is a little-endian protection class followed by the wrapped key.
    public func fileKey(_ blob: Data) throws -> Data {
        guard blob.count >= 44 else { throw BackupCryptoError.missingKey }
        let b = [UInt8](blob)
        let id = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
        guard let classKey = keys[id], let key = Crypto.unwrap(Data(b[4...]), with: classKey) else { throw BackupCryptoError.missingKey }
        return key
    }
}
