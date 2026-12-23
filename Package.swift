// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Satchel",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Satchel", targets: ["Satchel"])],
    targets: [
        .systemLibrary(name: "CDevice", pkgConfig: "libimobiledevice-1.0", providers: [.brew(["libimobiledevice"])]),
        .target(name: "SatchelCore", linkerSettings: [.linkedLibrary("sqlite3"), .linkedLibrary("z")]),
        .target(name: "SatchelDevice", dependencies: ["CDevice", "SatchelCore"]),
        .executableTarget(name: "Satchel", dependencies: ["SatchelCore", "SatchelDevice"]),
        // Plain executable instead of XCTest, which needs a full Xcode install.
        .executableTarget(name: "satchel-check", dependencies: ["SatchelCore", "SatchelDevice"]),
    ],
    swiftLanguageModes: [.v5]
)
