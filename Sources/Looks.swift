// Looks.swift: lyric typefaces and lock screen clock styles.
import AppKit
import SwiftUI

enum LyricFont: String, CaseIterable, Identifiable {
    case auto, serif, sans, rounded, didot, hand, typewriter
    var id: String { rawValue }

    var name: String {
        switch self {
        case .auto: return "Match style"
        case .serif: return "Serif"
        case .sans: return "Sans"
        case .rounded: return "Rounded"
        case .didot: return "Didot"
        case .hand: return "Handwritten"
        case .typewriter: return "Typewriter"
        }
    }

    /// Fonts that come with every Mac. The first one found is used.
    var families: [String] {
        switch self {
        case .didot: return ["Didot", "Bodoni 72"]
        case .hand: return ["Bradley Hand", "Noteworthy", "Chalkboard SE"]
        case .typewriter: return ["American Typewriter", "Courier New"]
        default: return []
        }
    }
}

enum ClockStyle: String, CaseIterable, Identifiable {
    case auto, large, stacked, editorial, small, none
    var id: String { rawValue }

    var name: String {
        switch self {
        case .auto: return "Match style"
        case .large: return "Large"
        case .stacked: return "Stacked"
        case .editorial: return "Editorial"
        case .small: return "Small"
        case .none: return "No clock"
        }
    }
}

enum Typeface {
    /// Set from the app's settings. Read while drawing, on the main thread.
    nonisolated(unsafe) static var choice = LyricFont.auto

    /// `own` is the design a style uses when the choice is Match style.
    static func make(size: Double, weight: NSFont.Weight, italic: Bool, own: NSFontDescriptor.SystemDesign) -> NSFont {
        let plain = NSFont.systemFont(ofSize: size, weight: weight)
        func system(_ design: NSFontDescriptor.SystemDesign) -> NSFont {
            var d = plain.fontDescriptor.withDesign(design) ?? plain.fontDescriptor
            if italic { d = d.withSymbolicTraits(.italic) }
            return NSFont(descriptor: d, size: size) ?? plain
        }
        switch choice {
        case .auto: return system(own)
        case .serif: return system(.serif)
        case .sans: return system(.default)
        case .rounded: return system(.rounded)
        case .didot, .hand, .typewriter:
            guard var font = choice.families.lazy.compactMap({ NSFont(name: $0, size: size) }).first else {
                return system(.serif)
            }
            if weight.rawValue >= NSFont.Weight.semibold.rawValue {
                font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            }
            if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            return font
        }
    }

    static func font(size: Double, key: Bool, italic: Bool) -> NSFont {
        make(size: size, weight: key ? .bold : italic ? .regular : .medium, italic: italic, own: .serif)
    }

    static func measure(_ word: String, _ key: Bool, _ italic: Bool) -> (Double, Double) {
        let s = NSAttributedString(string: word, attributes: [.font: font(size: 100, key: key, italic: italic)]).size()
        return (Double(s.width), Double(s.height))
    }

    /// For SwiftUI text: the artist line, the floating lyrics and the menu.
    static func swiftUI(size: Double, weight: NSFont.Weight = .regular, italic: Bool = false,
                        own: NSFontDescriptor.SystemDesign = .serif) -> Font {
        Font(make(size: size, weight: weight, italic: italic, own: own) as CTFont)
    }
}

struct ClockView: View {
    var day: String
    var clock: String
    var height: CGFloat
    var design = Font.Design.serif     // the style's own look, for Match style
    var style = ClockStyle.auto

    var body: some View {
        Group {
            switch style {
            case .auto: classic(design)
            case .large:
                VStack(spacing: 0) {
                    Text(day).font(.system(size: height * 0.025, weight: .semibold))
                    Text(clock).font(.system(size: height * 0.165, weight: .thin)).monospacedDigit()
                }
            case .stacked:
                let parts = clock.split(whereSeparator: { !$0.isNumber }).map(String.init)
                VStack(spacing: -height * 0.03) {
                    Text(day).font(.system(size: height * 0.022, weight: .semibold, design: .rounded))
                        .padding(.bottom, height * 0.02)
                    Text(parts.first ?? clock).font(.system(size: height * 0.11, weight: .heavy, design: .rounded))
                    if parts.count > 1 {
                        Text(parts[1]).font(.system(size: height * 0.11, weight: .heavy, design: .rounded))
                    }
                }
                .monospacedDigit()
            case .editorial:
                VStack(spacing: height * 0.006) {
                    Text(clock).font(.system(size: height * 0.11, weight: .light, design: .serif)).monospacedDigit()
                    Text(day).font(.system(size: height * 0.028, weight: .regular, design: .serif).italic())
                }
            case .small:
                HStack(spacing: height * 0.012) {
                    Text(clock).font(.system(size: height * 0.034, weight: .semibold)).monospacedDigit()
                    Text(day).font(.system(size: height * 0.026, weight: .regular)).opacity(0.8)
                }
            case .none:
                EmptyView()
            }
        }
        .foregroundStyle(.white.opacity(0.92))
        .shadow(color: .black.opacity(0.3), radius: 8)
        .fixedSize()
    }

    private func classic(_ design: Font.Design) -> some View {
        VStack(spacing: 0) {
            Text(day).font(.system(size: height * 0.026, weight: .medium, design: design))
            Text(clock).font(.system(size: height * 0.12, weight: .medium, design: design)).monospacedDigit()
        }
    }

    /// Where the clock's centre sits, as a share of the screen height.
    static func centre(_ style: ClockStyle) -> Double {
        switch style {
        case .stacked: return 0.16
        case .small: return 0.075
        default: return 0.145
        }
    }
}
