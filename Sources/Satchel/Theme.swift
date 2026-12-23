import SwiftUI
import AppKit

/// `@State` became a macro whose plug-in ships only with Xcode. The property wrapper underneath still works, and this
/// name reaches it, so the app builds with the Command Line Tools alone.
typealias Local<T> = SwiftUI.State<T>

enum Theme {
    /// Bottle green: distinct from the system blue, readable on both appearances.
    static let accent = dynamic(light: (0.05, 0.42, 0.36), dark: (0.33, 0.78, 0.68))
    static let bubble = dynamic(light: (0.07, 0.44, 0.38), dark: (0.08, 0.42, 0.36))
    static let warning = dynamic(light: (0.72, 0.36, 0.02), dark: (1.0, 0.70, 0.32))
    static let card = Color(nsColor: .controlBackgroundColor)
    static let line = Color.primary.opacity(0.09)

    static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let c = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    /// Matches the height of the tallest card in a row.
    var fills = false
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding).frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
            .background(Theme.card, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
    }
}

/// Coloured symbol tile that identifies a kind of data everywhere it appears.
struct Tile: View {
    let symbol: String, color: Color
    var size: CGFloat = 30
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size).background(color.gradient, in: .rect(cornerRadius: size * 0.27)).accessibilityHidden(true)
    }
}

struct Avatar: View {
    let name: String
    var isGroup = false
    var size: CGFloat = 36
    var body: some View {
        let hue = Double(name.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360
        ZStack {
            Circle().fill(Color(hue: hue, saturation: 0.42, brightness: 0.62).gradient)
            if isGroup || name.first?.isLetter != true {
                Image(systemName: isGroup ? "person.2.fill" : "person.fill").font(.system(size: size * 0.38))
            } else {
                Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()).font(.system(size: size * 0.38, weight: .semibold))
            }
        }
        .foregroundStyle(.white).frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Simple front view of a phone or tablet, showing the device's own wallpaper when it's known.
struct DeviceShape<Screen: View>: View {
    let productType: String
    var height: CGFloat = 168
    var image: NSImage?
    @ViewBuilder var screen: Screen
    var body: some View {
        let pad = productType.hasPrefix("iPad")
        let width = height * (pad ? 0.74 : 0.485), corner = height * (pad ? 0.06 : 0.085), rim = height * 0.018
        ZStack {
            RoundedRectangle(cornerRadius: corner).fill(Color(white: 0.10))
            ZStack {
                if let image { Image(nsImage: image).resizable().scaledToFill().frame(width: width - rim * 2, height: height - rim * 2) }
                else { LinearGradient(colors: [Color(red: 0.62, green: 0.84, blue: 0.74), Color(red: 0.10, green: 0.45, blue: 0.42), Color(red: 0.05, green: 0.20, blue: 0.24)], startPoint: .topTrailing, endPoint: .bottomLeading) }
                screen
            }
            .frame(width: width - rim * 2, height: height - rim * 2).clipShape(.rect(cornerRadius: corner - rim))
            if !pad { Capsule().fill(.black).frame(width: width * 0.28, height: height * 0.028).frame(maxHeight: .infinity, alignment: .top).padding(.top, height * 0.036) }
        }
        .frame(width: width, height: height)
        .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(.white.opacity(0.22)))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 8)
    }
}
extension DeviceShape where Screen == EmptyView {
    init(productType: String, height: CGFloat = 168, image: NSImage? = nil) { self.init(productType: productType, height: height, image: image) { EmptyView() } }
}

struct Page<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 22) { content }.padding(28).frame(maxWidth: 980, alignment: .leading).frame(maxWidth: .infinity) }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader) }
}

struct Fact: View {
    let label: String, value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary).frame(width: 128, alignment: .leading)
            Text(value.isEmpty ? "Not available" : value).textSelection(.enabled).foregroundStyle(value.isEmpty ? .tertiary : .primary)
            Spacer(minLength: 0)
        }.accessibilityElement(children: .combine)
    }
}

extension Int64 { var bytes: String { formatted(.byteCount(style: .file)) } }
extension Double {
    var clock: String { Duration.seconds(self).formatted(.time(pattern: self >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
}
extension Date {
    var short: String { self <= .distantPast ? "" : formatted(date: .abbreviated, time: .shortened) }
    var listStamp: String {
        if self <= .distantPast { return "" }
        if Calendar.current.isDateInToday(self) { return formatted(date: .omitted, time: .shortened) }
        return Calendar.current.isDate(self, equalTo: .now, toGranularity: .year) ? formatted(.dateTime.day().month(.abbreviated)) : formatted(.dateTime.day().month(.abbreviated).year())
    }
}
