import SwiftUI

enum Theme {
    static let background = Color(red: 0.067, green: 0.078, blue: 0.090)
    static let panel = Color(red: 0.106, green: 0.125, blue: 0.141)
    static let raised = Color(red: 0.153, green: 0.176, blue: 0.196)
    static let text = Color(red: 0.949, green: 0.941, blue: 0.922)
    static let dim = Color(red: 0.608, green: 0.647, blue: 0.678)
    static let accent = Color(red: 1.0, green: 0.722, blue: 0.302)
    static let onAccent = Color(red: 0.137, green: 0.086, blue: 0.0)
    static let recording = Color(red: 1.0, green: 0.353, blue: 0.310)
    static let corner: CGFloat = 14
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.corner))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.corner))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.corner))
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step: Double = 0.01
    var format: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).foregroundStyle(Theme.dim).monospacedDigit()
            }
            .font(.subheadline)
            Slider(value: $value, in: range, step: step) { Text(title) }
                .accessibilityValue(format(value))
        }
    }
}

struct CoverImage: View {
    let song: Song
    var size: CGFloat = 56

    var body: some View {
        Group {
            if let image = UIImage(contentsOfFile: song.coverURL.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Theme.raised
                    Image(systemName: "music.mic").font(.system(size: size * 0.36)).foregroundStyle(Theme.dim)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.16))
        .accessibilityHidden(true)
    }
}

enum Format {
    static func time(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func key(_ value: Int) -> String {
        value == 0 ? "Gốc" : value > 0 ? "+\(value)" : "−\(-value)"
    }

    static func offset(_ value: Double) -> String {
        String(format: "%+.2f giây", value)
    }

    static func date(_ stamp: Double) -> String {
        Date(timeIntervalSince1970: stamp).formatted(
            .dateTime.day().month().hour().minute().locale(Locale(identifier: "vi_VN")))
    }
}
