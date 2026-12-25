// Pages.swift: the app window. A sidebar of pages, with Now playing (the Stage) as home.
import AppKit
import Carbon
import SwiftUI

// MARK: - Settings shared by the pages

enum AppMode: String, CaseIterable, Identifiable {
    case auto, light, dark
    var id: String { rawValue }
    var name: String { self == .auto ? "Auto" : self == .light ? "Light" : "Dark" }
    var scheme: ColorScheme? { self == .auto ? nil : self == .light ? .light : .dark }
}

/// Background colours for the app window. Each has a hue; light and dark mode make their own shade of it.
enum Swatch: String, CaseIterable, Identifiable {
    case midnight, graphite, ocean, forest, rose, sand
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var hex: String {
        switch self {
        case .midnight: return "#2A2D5C"
        case .graphite: return "#3A3A40"
        case .ocean: return "#1F5472"
        case .forest: return "#255A3E"
        case .rose: return "#7A2F4A"
        case .sand: return "#7A6447"
        }
    }
}

extension Color {
    init(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt64(clean, radix: 16) ?? 0x3B2F5C
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    /// The same hue at a set saturation and brightness.
    func shade(saturation: Double, brightness: Double) -> Color {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: Double(h), saturation: min(Double(s), saturation), brightness: brightness)
    }
}

/// The window's colours, worked out from the Appearance settings.
struct Palette {
    var background: Color
    var sidebar: Color
    var card: Color
    var accent: Color
    var dark: Bool

    @MainActor static func make(_ o: Options, cover: Color, scheme: ColorScheme) -> Palette {
        let dark = scheme == .dark
        let base: Color
        switch o.backdrop {
        case "cover": base = cover
        case "custom": base = Color(hex: o.customColor)
        default: base = Color(hex: Swatch(rawValue: o.backdrop)?.hex ?? "#2A2D5C")
        }
        let bg = dark ? base.shade(saturation: 0.45, brightness: 0.13) : base.shade(saturation: 0.10, brightness: 0.97)
        let side = dark ? base.shade(saturation: 0.45, brightness: 0.17) : base.shade(saturation: 0.12, brightness: 0.93)
        let accent = o.accent == "match" ? base.shade(saturation: 0.6, brightness: dark ? 0.95 : 0.65) : Color(hex: o.accent)
        return Palette(background: bg, sidebar: side, card: Color.primary.opacity(dark ? 0.06 : 0.045), accent: accent, dark: dark)
    }
}

// MARK: - Recent songs

struct RecentSong: Codable, Identifiable, Equatable {
    var title: String
    var artist: String
    var source: String
    var lyrics: String        // timed, plain or none
    var at: Date
    var id: String { title + "|" + artist }
}

@MainActor
final class Recents: ObservableObject {
    @Published private(set) var songs: [RecentSong] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: "recentSongs"),
           let saved = try? JSONDecoder().decode([RecentSong].self, from: data) { songs = saved }
    }

    func add(_ song: Song, source: String, lyrics: String) {
        let entry = RecentSong(title: song.cleanTitle, artist: song.artist, source: source, lyrics: lyrics, at: Date())
        songs.removeAll { $0.id == entry.id }
        songs.insert(entry, at: 0)
        if songs.count > 40 { songs.removeLast(songs.count - 40) }
        if let data = try? JSONEncoder().encode(songs) { UserDefaults.standard.set(data, forKey: "recentSongs") }
    }

    func clear() {
        songs = []
        UserDefaults.standard.removeObject(forKey: "recentSongs")
    }

    /// The timing the user set for a song, by the title and artist Music or Spotify reported.
    static func nudge(_ title: String, _ artist: String) -> Double {
        UserDefaults.standard.double(forKey: "nudge|" + title + "|" + artist)
    }
}

// MARK: - The window

enum Page: String, CaseIterable, Identifiable {
    case now, styles, look, lyrics, settings, about
    var id: String { rawValue }
    var name: String {
        switch self {
        case .now: return "Now playing"
        case .styles: return "Styles"
        case .look: return "Look"
        case .lyrics: return "Lyrics"
        case .settings: return "Settings"
        case .about: return "About"
        }
    }
    var icon: String {
        switch self {
        case .now: return "play.circle"
        case .styles: return "drop"
        case .look: return "textformat"
        case .lyrics: return "music.mic"
        case .settings: return "gearshape"
        case .about: return "info.circle"
        }
    }
}

/// What the pages can ask the app to do.
struct AppActions {
    var preview: () -> Void
    var welcome: () -> Void
    var checkUpdates: () -> Void
    var feedback: () -> Void
    var remove: () -> Void
}

/// Lets the menu bar open a page.
@MainActor
final class Navigator: ObservableObject {
    @Published var page = Page.now
}

struct AppWindow: View {
    @ObservedObject var options: Options
    @ObservedObject var display: Display
    @ObservedObject var now: NowPlaying
    @ObservedObject var recents: Recents
    @ObservedObject var nav: Navigator
    var actions: AppActions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pal = Palette.make(options, cover: now.tint, scheme: options.mode.scheme ?? scheme)
        HStack(spacing: 0) {
            sidebar(pal)
            Group {
                switch nav.page {
                case .now:
                    StageView(options: options, display: display, now: now,
                              tryFullScreen: actions.preview, openStyles: { nav.page = .styles })
                case .styles: StylesPage(options: options, display: display, now: now, pal: pal)
                case .look: LookPage(options: options, pal: pal)
                case .lyrics: LyricsPage(options: options, display: display, now: now, recents: recents, pal: pal)
                case .settings: SettingsPage(options: options, display: display, pal: pal, actions: actions)
                case .about: AboutPage(pal: pal, actions: actions)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pal.background)
        }
        .tint(pal.accent)
        .preferredColorScheme(options.mode.scheme)
        .frame(minWidth: 940, minHeight: 600)
        .animation(.easeInOut(duration: 0.4), value: now.tint)
    }

    private func sidebar(_ pal: Palette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26)
                Text("Muséa").font(.system(size: 15, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.top, 40)
            .padding(.bottom, 14)
            ForEach(Page.allCases) { p in
                Button { nav.page = p } label: {
                    HStack(spacing: 10) {
                        Image(systemName: p.icon).frame(width: 18)
                        Text(p.name)
                        Spacer()
                    }
                    .font(.system(size: 13, weight: nav.page == p ? .semibold : .regular))
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(nav.page == p ? pal.accent.opacity(0.22) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(p == .settings ? KeyboardShortcut(",") : nil)
            }
            Spacer()
            miniPlayer(pal)
        }
        .padding(10)
        .frame(width: 210)
        .frame(maxHeight: .infinity)
        .background(pal.sidebar)
    }

    private func miniPlayer(_ pal: Palette) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(now.tint.opacity(0.4))
                if let art = now.cover { Image(decorative: art, scale: 1).resizable() }
                else { Image(systemName: "music.note").foregroundStyle(.secondary) }
            }
            .frame(width: 38, height: 38)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 1) {
                Text(now.title.isEmpty ? "Nothing playing" : now.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(now.title.isEmpty ? "Apple Music or Spotify" : now.source + (now.playing ? "" : " · Paused"))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(pal.card))
        .onTapGesture { nav.page = .now }
    }
}

// MARK: - Building blocks

private struct PageFrame<Content: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 24, weight: .bold))
                    Text(subtitle).foregroundStyle(.secondary)
                }
                content
            }
            .padding(.horizontal, 30)
            .padding(.top, 40)
            .padding(.bottom, 30)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Card<Content: View>: View {
    var pal: Palette
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.system(size: 13, weight: .semibold)) }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(pal.card))
    }
}

private struct Row<Trailing: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing
        }
    }
}

private func labeledSlider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
        Slider(value: value, in: range).controlSize(.small)
    }
}

// MARK: - Styles

private struct StyleCard: View {
    var style: LyricStyle
    var chosen: Bool
    var cover: CGImage?
    var tint: Color
    var pal: Palette
    var pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack { thumbnail }
                    .frame(height: 112)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(chosen ? pal.accent : .clear, lineWidth: 2.5))
                HStack(spacing: 6) {
                    Image(systemName: style.icon).foregroundStyle(chosen ? pal.accent : .secondary)
                    Text(style.name).font(.system(size: 13, weight: .semibold))
                }
                Text(StylesPage.blurb(style)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A small impression of each style, drawn from the cover that's playing.
    @ViewBuilder private var thumbnail: some View {
        let photo = Group {
            if let cover { Image(decorative: cover, scale: 1).resizable().aspectRatio(contentMode: .fill) }
            else { LinearGradient(colors: [tint, tint.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing) }
        }
        switch style {
        case .melt:
            photo.blur(radius: 3).overlay(Color.black.opacity(0.15))
            Text("hold me").font(.system(size: 20, weight: .bold)).foregroundStyle(.white).shadow(radius: 4)
        case .bass:
            photo.saturation(0).contrast(1.5).colorMultiply(tint).overlay(Color.black.opacity(0.25))
            Text("HOLD").font(Font(TextShape.bassFont(30) as CTFont)).foregroundStyle(.white)
        case .fog:
            photo.blur(radius: 6).overlay(Color.white.opacity(0.5))
            Text("hold me").font(.system(size: 20, weight: .bold)).foregroundStyle(.black.opacity(0.55))
        case .picture:
            if let own = OwnPicture.thumbnail() {
                Image(decorative: own, scale: 1).resizable().aspectRatio(contentMode: .fill).overlay(Color.black.opacity(0.25))
                Text("hold me").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).shadow(radius: 4)
            } else {
                LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(spacing: 4) {
                    Image(systemName: "photo.badge.plus").font(.system(size: 24))
                    Text("Choose a picture").font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.8))
            }
        case .painting:
            Color(red: 0.94, green: 0.91, blue: 0.87)
            photo.blur(radius: 1.5).opacity(0.75).mask(
                LinearGradient(colors: [.black, .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text("hold me").font(.system(size: 20, weight: .heavy)).foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 2)
        case .stardust:
            Color.black
            photo.blur(radius: 8).opacity(0.5)
            Text("· hold ·").font(.system(size: 18, weight: .light, design: .serif)).foregroundStyle(.white).tracking(4)
        case .constellation:
            Color(red: 0.04, green: 0.04, blue: 0.1)
            Text("✦ — ✦ — ✦").font(.system(size: 15)).foregroundStyle(.white.opacity(0.85))
        case .chaos:
            photo.blur(radius: 10).overlay(Color.black.opacity(0.3))
            Text("hold").font(.system(size: 26, weight: .bold, design: .serif).italic()).foregroundStyle(.white).rotationEffect(.degrees(-8))
        case .surprise:
            LinearGradient(colors: [tint, .purple.opacity(0.6), .orange.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "shuffle").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
        }
    }
}

struct StylesPage: View {
    @ObservedObject var options: Options
    @ObservedObject var display: Display
    @ObservedObject var now: NowPlaying
    var pal: Palette

    static let main: [LyricStyle] = [.melt, .bass, .fog, .picture]
    static let more: [LyricStyle] = [.painting, .stardust, .constellation, .chaos, .surprise]

    static func blurb(_ s: LyricStyle) -> String {
        switch s {
        case .melt: return "Liquid over the cover, moving with the beat"
        case .bass: return "For rap and heavy bass"
        case .fog: return "Words wiped on a fogged-up window"
        case .picture: return "A photo you choose, with the lyrics over it"
        case .painting: return "The song paints the cover in"
        case .stardust: return "Words drawn in the cover's dots"
        case .constellation: return "Each line becomes stars"
        case .chaos: return "Words scattered across the screen"
        case .surprise: return "A different style for each song"
        }
    }

    var body: some View {
        PageFrame(title: "Styles", subtitle: "How lyrics look on your lock screen. Each one uses the song that's playing.") {
            behind
            grid(StylesPage.main, columns: 4)
            Text("More styles").font(.system(size: 15, weight: .semibold)).padding(.top, 4)
            grid(StylesPage.more, columns: 5)
            Card(pal: pal, title: options.style.name + " settings") {
                StyleSettings(options: options, display: display)
            }
        }
    }

    /// The album cover or your own picture, under whichever style is chosen.
    private var behind: some View {
        Card(pal: pal, title: nil) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Behind the styles").font(.system(size: 13, weight: .semibold))
                    Text(options.pictureBehind ? "Every style uses your picture instead of the album cover."
                                               : "Each style uses the album cover of the song that's playing.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                if options.pictureBehind {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7).fill(Color.gray.opacity(0.25))
                        if let own = OwnPicture.thumbnail() {
                            Image(decorative: own, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        }
                    }
                    .frame(width: 56, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    Button("Change…") { OwnPicture.choose(options, useAsStyle: false) }.controlSize(.small)
                }
                Picker("", selection: Binding(
                    get: { options.pictureBehind },
                    set: { want in
                        // Choosing Your picture with none chosen yet asks for one first.
                        if want && !OwnPicture.exists && !OwnPicture.choose(options, useAsStyle: false) { return }
                        options.pictureBehind = want
                    })) {
                    Text("Album cover").tag(false)
                    Text("Your picture").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }
        }
    }

    private func grid(_ list: [LyricStyle], columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
            ForEach(list) { s in
                StyleCard(style: s, chosen: options.style == s, cover: now.cover, tint: now.tint, pal: pal) {
                    withAnimation(.easeOut(duration: 0.2)) { options.style = s }
                }
            }
        }
    }
}

/// The sliders for whichever style is chosen. Used on the Styles page and in Now playing.
struct StyleSettings: View {
    @ObservedObject var options: Options
    @ObservedObject var display: Display

    var body: some View {
        let style = options.style
        let melt = style == .melt || style == .surprise
        let beaty = melt || [.bass, .fog, .painting].contains(style)
        VStack(alignment: .leading, spacing: 10) {
            if beaty { labeledSlider(style == .bass ? "Kick" : "Beat", $options.beat, 0...1) }
            if melt { labeledSlider("Photo melt", $options.photoMelt, 0...1) }
            if style == .picture {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.25))
                        if let own = OwnPicture.thumbnail() {
                            Image(decorative: own, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 80, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text(OwnPicture.exists ? "Stays the same for every song." : "Pick any photo from your Mac.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button(OwnPicture.exists ? "Change Picture…" : "Choose Picture…") { OwnPicture.choose(options) }
                        .controlSize(.small)
                }
                labeledSlider("Dim the picture", $options.pictureDim, 0...0.7)
            }
            if [.stardust, .constellation, .chaos, .surprise, .picture].contains(style) {
                labeledSlider("Energy", $options.energy, 0.3...1.7)
            }
            if style != .picture {
                labeledSlider(style == .painting ? "Painting speed" : style == .fog ? "Fog drift" : "Background", $options.speed, 0...2.5)
            }
            if beaty {
                Toggle("Follow the real beat", isOn: $options.followsBeat).toggleStyle(.switch).controlSize(.small)
                if options.followsBeat && !display.beatNote.isEmpty {
                    Text(display.beatNote).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Reset sliders") {
                    options.energy = 1; options.speed = 1; options.textSize = 1; options.beat = 0.25; options.photoMelt = 0.3; options.pictureDim = 0.3
                }
                .controlSize(.small)
            }
        }
    }
}

// MARK: - Look

struct LookPage: View {
    @ObservedObject var options: Options
    var pal: Palette

    var body: some View {
        PageFrame(title: "Look", subtitle: "The font, clock and text size, for every style.") {
            Card(pal: pal, title: "Font") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 7), spacing: 10) {
                    ForEach(LyricFont.allCases) { f in
                        tile(chosen: options.font == f, pick: { options.font = f }) {
                            Text("Aa").font(sample(f)).frame(height: 34)
                            Text(f.name).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            Card(pal: pal, title: "Clock") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                    ForEach(ClockStyle.allCases) { c in
                        tile(chosen: options.clockStyle == c, pick: { options.clockStyle = c }) {
                            clockSample(c).frame(height: 34)
                            Text(c.name).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            Card(pal: pal, title: "Text size") {
                Slider(value: $options.textSize, in: 0.7...1.2) {
                    EmptyView()
                } minimumValueLabel: { Image(systemName: "textformat.size.smaller") } maximumValueLabel: { Image(systemName: "textformat.size.larger") }
                .frame(maxWidth: 420)
            }
        }
    }

    private func tile<C: View>(chosen: Bool, pick: @escaping () -> Void, @ViewBuilder _ content: () -> C) -> some View {
        Button(action: pick) {
            VStack(spacing: 4) { content() }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(chosen ? pal.accent.opacity(0.25) : pal.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(chosen ? pal.accent : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sample(_ f: LyricFont) -> Font {
        let keep = Typeface.choice
        Typeface.choice = f
        let font = Typeface.swiftUI(size: 24, weight: .semibold, own: .default)
        Typeface.choice = keep
        return font
    }

    @ViewBuilder private func clockSample(_ c: ClockStyle) -> some View {
        switch c {
        case .auto: Text("9:41").font(.system(size: 20, weight: .medium))
        case .large: Text("9:41").font(.system(size: 24, weight: .thin))
        case .stacked: VStack(spacing: -4) { Text("09"); Text("41") }.font(.system(size: 13, weight: .heavy, design: .rounded))
        case .editorial: Text("9:41").font(.system(size: 20, weight: .light, design: .serif))
        case .small: Text("9:41 Mon").font(.system(size: 12, weight: .semibold))
        case .none: Text("—").font(.system(size: 20)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Lyrics

struct LyricsPage: View {
    @ObservedObject var options: Options
    @ObservedObject var display: Display
    @ObservedObject var now: NowPlaying
    @ObservedObject var recents: Recents
    var pal: Palette

    var body: some View {
        PageFrame(title: "Lyrics", subtitle: "Timing, floating lyrics, and the songs Muséa has seen.") {
            HStack(alignment: .top, spacing: 14) {
                Card(pal: pal, title: "This song's timing") {
                    if now.title.isEmpty {
                        Text("Play a song to nudge its lyrics.").foregroundStyle(.secondary)
                    } else {
                        Text(now.title).foregroundStyle(.secondary).lineLimit(1)
                        HStack {
                            Button { options.shiftLyrics(0.25) } label: { Label("Earlier", systemImage: "backward") }
                            Spacer()
                            Text(options.nudgeText).monospacedDigit()
                            Spacer()
                            Button { options.shiftLyrics(-0.25) } label: { Label("Later", systemImage: "forward") }
                        }
                        if options.nudge != 0 {
                            Button("Reset for this song") { options.shiftLyrics(-options.nudge) }.controlSize(.small)
                        }
                    }
                }
                Card(pal: pal, title: nil) {
                    Row(title: "Floating lyrics", detail: "Above your windows while you work. Drag it anywhere, resize it from the corner, point at it for controls.") {
                        Toggle("", isOn: $options.floating).toggleStyle(.switch).labelsHidden()
                    }
                }
            }
            HStack {
                Text("Recent songs").font(.system(size: 15, weight: .semibold))
                Spacer()
                if !recents.songs.isEmpty { Button("Clear") { recents.clear() }.controlSize(.small) }
            }
            Card(pal: pal, title: nil) {
                if recents.songs.isEmpty {
                    Text("Songs you play will show up here.").foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(recents.songs) { song in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title).lineLimit(1)
                                    Text(song.artist + " · " + song.source).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text(detail(song)).font(.system(size: 12)).foregroundStyle(song.lyrics == "none" ? Color.orange : .secondary)
                            }
                            .padding(.vertical, 8)
                            if song != recents.songs.last { Divider() }
                        }
                    }
                }
            }
        }
    }

    private func detail(_ song: RecentSong) -> String {
        let kind = song.lyrics == "timed" ? "Timed lyrics" : song.lyrics == "plain" ? "Untimed lyrics" : "No lyrics found"
        guard song.lyrics != "none" else { return kind }
        let n = UserDefaults.standard.double(forKey: "nudge|" + song.title + "|" + song.artist)
        if n == 0 { return kind + " · on time" }
        return kind + String(format: " · %.2f s %@", abs(n), n > 0 ? "earlier" : "later")
    }
}

// MARK: - Settings

struct SettingsPage: View {
    @ObservedObject var options: Options
    @ObservedObject var display: Display
    var pal: Palette
    var actions: AppActions
    @State private var music = "…"
    @State private var spotify = "…"
    @State private var custom = Color(hex: "#3B2F5C")
    @State private var accentColor = Color.blue

    var body: some View {
        PageFrame(title: "Settings", subtitle: "How Muséa behaves and looks.") {
            HStack(alignment: .top, spacing: 14) {
                Card(pal: pal, title: "General") {
                    Row(title: "Show on lock screen", detail: nil) { toggle($options.enabled) }
                    Divider()
                    Row(title: "Open when I log in", detail: options.loginProblem.isEmpty ? nil : options.loginProblem) {
                        Toggle("", isOn: $options.opensAtLogin).toggleStyle(.switch).labelsHidden()
                            .onChange(of: options.opensAtLogin) { _, on in options.setOpensAtLogin(on) }
                    }
                    Divider()
                    Row(title: "Music controls on the lock screen", detail: "Move the mouse on the lock screen to show them") {
                        toggle($options.lockControls)
                    }
                    Divider()
                    Row(title: "Keep the screen on while music plays", detail: "On the lock screen, so the lyrics don't go dark") {
                        toggle($options.keepAwake)
                    }
                    Divider()
                    Row(title: "Battery saver", detail: "On battery: draws half as often. Always stops when the display sleeps") {
                        toggle($options.batterySaver)
                    }
                    Divider()
                    Row(title: "Version " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""),
                        detail: "Checks for updates once a day") {
                        Button("Check now", action: actions.checkUpdates).controlSize(.small)
                    }
                }
                Card(pal: pal, title: "Permissions") {
                    Row(title: "Apple Music", detail: nil) { status(music) }
                    Divider()
                    Row(title: "Spotify", detail: "Works from the desktop app, even without this") { status(spotify) }
                    Divider()
                    Row(title: "Sound, for the beat", detail: nil) {
                        status(display.beatNote.hasPrefix("Hearing") ? "Allowed" : display.beatNote.isEmpty ? "Checked while a song plays" : "Not allowed")
                    }
                    HStack {
                        Spacer()
                        Button("Open Privacy Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                        }
                        .controlSize(.small)
                    }
                }
            }
            Card(pal: pal, title: "Appearance") {
                Row(title: "Mode", detail: nil) {
                    Picker("", selection: $options.mode) {
                        ForEach(AppMode.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 220)
                }
                Divider()
                Text("Background").font(.system(size: 12)).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    swatch("From the cover", fill: AnyShapeStyle(LinearGradient(colors: [.orange, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)), chosen: options.backdrop == "cover") { options.backdrop = "cover" }
                    ForEach(Swatch.allCases) { s in
                        swatch(s.name, fill: AnyShapeStyle(Color(hex: s.hex)), chosen: options.backdrop == s.rawValue) { options.backdrop = s.rawValue }
                    }
                    VStack(spacing: 4) {
                        ColorPicker("", selection: $custom, supportsOpacity: false).labelsHidden()
                            .onChange(of: custom) { _, c in options.customColor = c.hex; options.backdrop = "custom" }
                            .frame(width: 34, height: 34)
                        Text("Custom").font(.system(size: 10.5)).foregroundStyle(options.backdrop == "custom" ? pal.accent : .secondary)
                    }
                }
                Divider()
                Row(title: "Accent", detail: "The colour of selections, switches and sliders") {
                    Picker("", selection: Binding(get: { options.accent == "match" ? "match" : "custom" },
                                                  set: { options.accent = $0 == "match" ? "match" : accentColor.hex })) {
                        Text("Match background").tag("match")
                        Text("Custom").tag("custom")
                    }
                    .labelsHidden().frame(width: 170)
                    if options.accent != "match" {
                        ColorPicker("", selection: $accentColor, supportsOpacity: false).labelsHidden()
                            .onChange(of: accentColor) { _, c in options.accent = c.hex }
                    }
                }
            }
            Card(pal: pal, title: "Help") {
                Row(title: "Welcome guide", detail: "The first-launch tour") { Button("Open", action: actions.welcome).controlSize(.small) }
                Divider()
                Row(title: "Something wrong?", detail: "Sends your recent log so it can be fixed") {
                    Button("Send feedback", action: actions.feedback).controlSize(.small)
                }
                Divider()
                Row(title: "Remove Muséa", detail: "Deletes the app, its settings and its permissions") {
                    Button("Remove…", role: .destructive, action: actions.remove).controlSize(.small)
                }
            }
        }
        .task {
            custom = Color(hex: options.customColor)
            if options.accent != "match" { accentColor = Color(hex: options.accent) }
            async let m = SettingsPage.automation("com.apple.Music")
            async let s = SettingsPage.automation("com.spotify.client")
            (music, spotify) = await (m, s)
        }
    }

    private func toggle(_ b: Binding<Bool>) -> some View {
        Toggle("", isOn: b).toggleStyle(.switch).labelsHidden()
    }

    private func status(_ text: String) -> some View {
        let ok = text == "Allowed"
        let bad = text == "Not allowed"
        return Text(text).font(.system(size: 12, weight: .medium))
            .foregroundStyle(ok ? Color.green : bad ? Color.orange : .secondary)
    }

    private func swatch(_ name: String, fill: AnyShapeStyle, chosen: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            VStack(spacing: 4) {
                Circle().fill(fill).frame(width: 30, height: 30)
                    .overlay(Circle().strokeBorder(chosen ? pal.accent : Color.primary.opacity(0.15), lineWidth: chosen ? 2.5 : 1))
                Text(name).font(.system(size: 10.5)).foregroundStyle(chosen ? pal.accent : .secondary).lineLimit(1)
            }
            .frame(width: 66)
        }
        .buttonStyle(.plain)
    }

    /// Whether Muséa may talk to an app, without ever asking.
    nonisolated static func automation(_ bundleID: String) async -> String {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                let code = target.aeDesc.map { AEDeterminePermissionToAutomateTarget($0, typeWildCard, typeWildCard, false) } ?? -1
                switch Int(code) {
                case Int(noErr): done.resume(returning: "Allowed")
                case -1743: done.resume(returning: "Not allowed")
                case -1744: done.resume(returning: "Not asked yet")
                case -600: done.resume(returning: "Open the app to check")
                default: done.resume(returning: "Unknown")
                }
            }
        }
    }
}

// MARK: - About

struct AboutPage: View {
    var pal: Palette
    var actions: AppActions
    @State private var copied = false

    static let install = "curl -fsSL https://raw.githubusercontent.com/KshitijDhariwal/musea/main/install.sh | bash"

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 110, height: 110)
            Text("Muséa").font(.system(size: 30, weight: .bold))
            Text("Version " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " · by KshitijDhariwal")
                .foregroundStyle(.secondary)
            Text("Lyrics from LRCLIB. Covers from Apple Music and Spotify.\nLock screen technique from SkyLightWindow by Lakr233 (MIT License).")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/KshitijDhariwal/musea")!) }
                Button("What's new") { NSWorkspace.shared.open(URL(string: "https://github.com/KshitijDhariwal/musea/releases")!) }
                Button(copied ? "Install line copied" : "Share with a friend") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AboutPage.install, forType: .string)
                    copied = true
                }
            }
            .padding(.top, 6)
            if copied {
                Text("Send it to a friend. They paste it into Terminal on their Mac.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
