// App.swift: menu bar app, Music connection and the lock screen window.
import AppKit
import Combine
import CoreImage
import IOKit.ps
import ServiceManagement
import SwiftUI
import Vision

// MARK: - Log (~/Library/Logs/Musea.log)

func log(_ message: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Musea.log")
    let data = Data("\(Date()) \(message)\n".utf8)
    if let h = try? FileHandle(forWritingTo: url) {
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data)
        try? h.close()
    } else {
        try? data.write(to: url)
    }
}

// MARK: - Lock screen layer
// Uses Apple's private SkyLight framework. Technique from
// github.com/Lakr233/SkyLightWindow (MIT License).

final class LockLayer {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias ThreeInts = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    private let connection: Int32
    private let space: Int32
    private let addWindows: AddWindows

    /// nil if this macOS version no longer has the functions.
    init?() {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let a = dlsym(lib, "SLSMainConnectionID"),
              let b = dlsym(lib, "SLSSpaceCreate"),
              let c = dlsym(lib, "SLSSpaceSetAbsoluteLevel"),
              let d = dlsym(lib, "SLSShowSpaces"),
              let e = dlsym(lib, "SLSSpaceAddWindowsAndRemoveFromSpaces")
        else { return nil }
        connection = unsafeBitCast(a, to: MainConnection.self)()
        space = unsafeBitCast(b, to: ThreeInts.self)(connection, 1, 0)
        addWindows = unsafeBitCast(e, to: AddWindows.self)
        let levelResult = unsafeBitCast(c, to: ThreeInts.self)(connection, space, 400)
        let showResult = unsafeBitCast(d, to: ShowSpaces.self)(connection, [NSNumber(value: space)] as CFArray)
        log("lock layer: space=\(space) level=\(levelResult) show=\(showResult)")
    }

    func lift(_ windowNumber: Int) {
        let r = addWindows(connection, space, [NSNumber(value: windowNumber)] as CFArray, 7)
        log("lock layer: window \(windowNumber) added, result=\(r)")
    }
}

// MARK: - What the lock screen shows

struct Theme {
    var id: Int
    var art: CGImage?          // melted into soft colour
    var cover: CGImage?        // the real cover, slightly softened
    var tones: [Tone]
    var dots: [UInt8]          // the cover as Stardust's coloured dots, RGBA
    var photoSoft: [UInt8]     // the cover for Melt, very blurred and lightly blurred
    var photoClear: [UInt8]
    var meltShare = 1.0        // how much of the Photo melt slider suits this cover

    static func color(_ t: Tone, maxSaturation: Double, brightness: Double) -> Color {
        Color(hue: t.h, saturation: min(t.s, maxSaturation), brightness: brightness)
    }

    static let blank = Theme.invented(id: 0, title: "Muséa")

    /// For songs without a cover: invented colours, flowing from one to the next.
    static func invented(id: Int, title: String) -> Theme {
        let tones = Tone.invented(for: title)
        let n = DustPainter.side
        var dots: [UInt8] = []
        dots.reserveCapacity(n * n * 4)
        let ends = tones.map { tone -> [Double] in
            let color = NSColor(hue: tone.h, saturation: tone.s, brightness: tone.b, alpha: 1)
            guard let c = color.usingColorSpace(.sRGB) else { return [0.5, 0.5, 0.5] }
            return [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]
        }
        for y in 0..<n {
            for x in 0..<n {
                let mix = Double(x + y) / Double(2 * n - 2)
                for part in 0..<3 {
                    let value = ends[0][part] * (1 - mix) + ends[2][part] * mix
                    dots.append(UInt8(min(255, max(0, 255 * value))))
                }
                dots.append(255)
            }
        }
        return Theme(id: id, art: nil, cover: nil, tones: tones, dots: dots, photoSoft: dots, photoClear: dots)
    }
}

enum LyricStyle: String, CaseIterable, Identifiable {
    case melt, bass, fog, picture, painting, stardust, constellation, chaos, surprise
    var id: String { rawValue }

    var name: String {
        switch self {
        case .melt: return "Melt"
        case .bass: return "Bass"
        case .fog: return "Fog"
        case .picture: return "Your picture"
        case .painting: return "Painting"
        case .stardust: return "Stardust"
        case .constellation: return "Song constellation"
        case .chaos: return "Classy chaos"
        case .surprise: return "Surprise me"
        }
    }
    var icon: String {
        switch self {
        case .melt: return "drop"
        case .bass: return "speaker.wave.3"
        case .fog: return "cloud.fog"
        case .picture: return "photo"
        case .painting: return "paintbrush.pointed"
        case .stardust: return "sparkles"
        case .constellation: return "moon.stars"
        case .chaos: return "textformat.size"
        case .surprise: return "shuffle"
        }
    }

    /// Surprise me gives every song a style of its own, the same one each time.
    func resolved(for title: String) -> LyricStyle {
        guard self == .surprise else { return self }
        var d = Dice("style " + title)
        let all: [LyricStyle] = [.melt, .bass, .fog, .painting, .stardust, .constellation, .chaos]
        return all[min(all.count - 1, Int(d.next() * Double(all.count)))]
    }
}

/// The choices made in the app window, saved between launches.
@MainActor
final class Options: ObservableObject {
    @Published var style: LyricStyle { didSet { store.set(style.rawValue, forKey: "style") } }
    @Published var energy: Double { didSet { store.set(energy, forKey: "energy") } }
    @Published var speed: Double { didSet { store.set(speed, forKey: "speed") } }
    @Published var textSize: Double { didSet { store.set(textSize, forKey: "textSize") } }
    @Published var beat: Double { didSet { store.set(beat, forKey: "beat") } }
    @Published var photoMelt: Double { didSet { store.set(photoMelt, forKey: "photoMelt") } }
    @Published var followsBeat: Bool { didSet { store.set(followsBeat, forKey: "followsBeat") } }
    @Published var enabled: Bool { didSet { store.set(enabled, forKey: "enabled") } }
    @Published var font: LyricFont { didSet { store.set(font.rawValue, forKey: "font"); Typeface.choice = font } }
    @Published var clockStyle: ClockStyle { didSet { store.set(clockStyle.rawValue, forKey: "clockStyle") } }
    @Published var floating: Bool { didSet { store.set(floating, forKey: "floating") } }
    @Published var batterySaver: Bool { didSet { store.set(batterySaver, forKey: "batterySaver") } }
    @Published var keepAwake: Bool { didSet { store.set(keepAwake, forKey: "keepAwake") } }
    @Published var lockControls: Bool { didSet { store.set(lockControls, forKey: "lockControls") } }
    @Published var pictureStamp: Double { didSet { store.set(pictureStamp, forKey: "pictureStamp") } }   // changes when a new picture is chosen
    @Published var pictureDim: Double { didSet { store.set(pictureDim, forKey: "pictureDim") } }
    @Published var pictureBehind: Bool { didSet { store.set(pictureBehind, forKey: "pictureBehind") } }   // your picture instead of the cover, for every style
    @Published var mode: AppMode { didSet { store.set(mode.rawValue, forKey: "appMode") } }
    @Published var backdrop: String { didSet { store.set(backdrop, forKey: "backdrop") } }      // "cover", a swatch name, or "custom"
    @Published var customColor: String { didSet { store.set(customColor, forKey: "customColor") } }
    @Published var accent: String { didSet { store.set(accent, forKey: "accent") } }          // "match" or a hex colour
    @Published var opensAtLogin: Bool
    @Published var loginProblem = ""
    @Published var nudge = 0.0          // seconds this song's lyrics are moved earlier (+) or later (-)
    private var nudgeKey = ""
    private let store = UserDefaults.standard

    init() {
        let saved = UserDefaults.standard
        // Bring over the choices made while the app was called LockLyrics.
        if !saved.bool(forKey: "movedFromLockLyrics") {
            if let old = UserDefaults(suiteName: "local.locklyrics") {
                for key in ["style", "energy", "speed", "textSize", "beat", "photoMelt", "followsBeat", "welcomed"] {
                    if let value = old.object(forKey: key) { saved.set(value, forKey: key) }
                }
            }
            saved.set(true, forKey: "movedFromLockLyrics")
        }
        style = LyricStyle(rawValue: saved.string(forKey: "style") ?? "") ?? .melt
        enabled = saved.object(forKey: "enabled") as? Bool ?? true
        font = LyricFont(rawValue: saved.string(forKey: "font") ?? "") ?? .auto
        clockStyle = ClockStyle(rawValue: saved.string(forKey: "clockStyle") ?? "") ?? .auto
        floating = saved.object(forKey: "floating") as? Bool ?? false
        batterySaver = saved.object(forKey: "batterySaver") as? Bool ?? true
        keepAwake = saved.object(forKey: "keepAwake") as? Bool ?? true
        lockControls = saved.object(forKey: "lockControls") as? Bool ?? false
        pictureStamp = saved.double(forKey: "pictureStamp")
        pictureDim = saved.object(forKey: "pictureDim") as? Double ?? 0.3
        pictureBehind = saved.object(forKey: "pictureBehind") as? Bool ?? false
        mode = AppMode(rawValue: saved.string(forKey: "appMode") ?? "") ?? .dark
        backdrop = saved.string(forKey: "backdrop") ?? "cover"
        customColor = saved.string(forKey: "customColor") ?? "#3B2F5C"
        accent = saved.string(forKey: "accent") ?? "match"
        energy = saved.object(forKey: "energy") as? Double ?? 1
        speed = saved.object(forKey: "speed") as? Double ?? 1
        textSize = saved.object(forKey: "textSize") as? Double ?? 1
        beat = saved.object(forKey: "beat") as? Double ?? 0.25
        photoMelt = saved.object(forKey: "photoMelt") as? Double ?? 0.3
        followsBeat = saved.object(forKey: "followsBeat") as? Bool ?? true
        opensAtLogin = SMAppService.mainApp.status == .enabled
        Typeface.choice = font
    }

    /// Called when the song changes, so its own timing nudge comes back.
    func useSong(_ key: String) {
        nudgeKey = key
        nudge = key.isEmpty ? 0 : store.double(forKey: "nudge|" + key)
    }

    func shiftLyrics(_ by: Double) {
        guard !nudgeKey.isEmpty else { return }
        nudge = min(5, max(-5, ((nudge + by) * 100).rounded() / 100))
        if nudge == 0 { store.removeObject(forKey: "nudge|" + nudgeKey) } else { store.set(nudge, forKey: "nudge|" + nudgeKey) }
        log("lyrics timing for this song: \(nudge)")
    }

    var nudgeText: String {
        if nudge == 0 { return "On time" }
        return String(format: "%.2f s %@", abs(nudge), nudge > 0 ? "earlier" : "later")
    }

    func setOpensAtLogin(_ on: Bool) {
        guard on != (SMAppService.mainApp.status == .enabled) else { return }
        loginProblem = ""
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            log("open at login: \(error)")
            loginProblem = "macOS didn't allow this. Add Muséa in System Settings > General > Login Items."
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// A placed word with its font and colour ready to draw.
struct ReadyWord: Identifiable {
    var id: Int
    var word: PlacedWord
    var font: Font
    var color: Color
}

struct ShownLine: Identifiable {
    var id: Int
    var words: [ReadyWord]
    var age: Double            // seconds since the line started
    var leaving: Double        // 0 while current, up to 1 as it flies away
}

/// One word's letters as a picture, in exactly the place its dots land.
struct Glyph: Identifiable {
    var id: Int
    var image: CGImage
    var x: Double, y: Double
    var time: Double
    var opacity = 0.0
}

struct SkyWord: Identifiable {
    var id: Int
    var text: String
    var font: Font
    var x: Double, y: Double
    var scale: Double, opacity: Double
    var tone: Int
}

/// Stars joined by lines. `lit` is how far each star has switched on.
struct StarChain {
    var points: [CGPoint]
    var lit: [Double]
    var flash: [Double]
    var tone: Int
}

struct Scene60 {
    var style = LyricStyle.chaos
    var melt: CGImage?
    var meltUnder: CGImage?    // the last song's picture, while the new one fades in
    var meltIn = 1.0
    var bassImage: CGImage?
    var bass: BassFrame?
    var paint: CGImage?
    var dust: CGImage?
    var glyphs: [Glyph] = []
    var finished: [StarChain] = []
    var current: [StarChain] = []
    var skyWords: [SkyWord] = []
    var captionY = 0.735
    var energy = 1.0
    var area = LyricsView.area(textSize: 1)
    var lines: [ShownLine] = []
    var caption = ""           // the artist, under a song title
    var day = "", clock = ""
    var theme = Theme.blank
    var clockStyle = ClockStyle.auto
    var lyricsIn = 1.0         // dips to 0 and back while one song hands over to the next
    var previewLeft: Double?   // seconds left, only for a preview on the desktop
    var time = 0.0             // runs slowly behind everything
    var fade = 0.0
    var impact = 0.0
    var calm = false
    var picture: CGImage?      // Your picture
    var pictureDim = 0.3
}

@MainActor
final class Display: ObservableObject {
    @Published var scene = Scene60()
    @Published var status = "Starting…"
    @Published var screen = CGSize(width: 1440, height: 900)
    @Published var windowPreview = true        // off while the lock screen is being drawn
    @Published var sample = true
    @Published var beatNote = ""
}

/// A full wallpaper made from the album cover: its colours melted together, with the cover resting in the middle.
struct ThemeWash: View {
    var theme: Theme
    var time: Double
    var impact: Double
    var darken = 0.0
    var showsCover = true

    var body: some View {
        GeometryReader { geo in
            let w: CGFloat = geo.size.width
            let h: CGFloat = geo.size.height
            ZStack {
                Theme.color(theme.tones[0], maxSaturation: 0.7, brightness: 0.22)
                if let art = theme.art {
                    // Two layers of the same colours turning against each other, so they swirl.
                    swirl(art, side: w * 1.3, degrees: time * 5)
                        .opacity(0.85)
                    swirl(art, side: w * 1.6, degrees: 140 - time * 7)
                        .offset(x: w * 0.09 * CGFloat(sin(time * 0.31)), y: w * 0.07 * CGFloat(cos(time * 0.27)))
                        .opacity(0.45)
                }
                ForEach(0..<3, id: \.self) { i in
                    spot(i)
                        .frame(width: w * 0.8, height: w * 0.72)
                        .position(place(i, w, h))
                }
                if showsCover, let cover = theme.cover { coverView(cover, w, h) }
                Color.black.opacity(0.28 + darken)
            }
            .frame(width: w, height: h)
            .clipped()
            .mask(strength(w, h))
        }
    }
}

extension ThemeWash {
    func swirl(_ art: CGImage, side: CGFloat, degrees: Double) -> some View {
        Image(decorative: art, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: side, height: side)
            .rotationEffect(.degrees(degrees))
    }

    func spot(_ i: Int) -> some View {
        let color = Theme.color(theme.tones[i], maxSaturation: 0.8, brightness: 0.75)
        let breathe: Double = 0.1 * sin(time * 0.9 + Double(i) * 2)
        let strength: Double = 0.42 + breathe + 0.3 * impact
        return Ellipse().fill(EllipticalGradient(colors: [color.opacity(strength), color.opacity(0)],
                                                 center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
    }

    func coverView(_ cover: CGImage, _ w: CGFloat, _ h: CGFloat) -> some View {
        let side: CGFloat = h * 0.95
        let grow: Double = 1.04 + 0.05 * sin(time * 0.45) + 0.04 * impact
        let sway: Double = 2.5 * sin(time * 0.33)
        let driftX: Double = 34 * sin(time * 0.38)
        let driftY: Double = 20 * cos(time * 0.29)
        return Image(decorative: cover, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: side, height: side)
            .mask(EllipticalGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black.opacity(0.9), location: 0.45),
                .init(color: .black.opacity(0.35), location: 0.75),
                .init(color: .black.opacity(0), location: 1)
            ], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
            .scaleEffect(grow)
            .rotationEffect(.degrees(sway))
            .opacity(0.6)
            .position(x: w / 2 + CGFloat(driftX), y: h * 0.47 + CGFloat(driftY))
    }

    /// Fully covers the normal wallpaper, except a soft opening around the password field.
    func strength(_ w: CGFloat, _ h: CGFloat) -> some View {
        ZStack {
            Color.black
            Ellipse()
                .fill(EllipticalGradient(stops: [
                    .init(color: .black.opacity(0.4), location: 0),
                    .init(color: .black.opacity(0.28), location: 0.4),
                    .init(color: .black.opacity(0.08), location: 0.75),
                    .init(color: .black.opacity(0), location: 1)
                ], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
                .frame(width: w * 0.5, height: h * 0.36)
                .position(x: w / 2, y: h * 0.92)
                .blendMode(.destinationOut)
        }
        .compositingGroup()
    }

    /// Each pool of colour wanders on its own path.
    func place(_ i: Int, _ w: CGFloat, _ h: CGFloat) -> CGPoint {
        let k = Double(i)
        let x: Double = 0.5 + 0.42 * sin(time * 0.42 + k * 2.1)
        let y: Double = 0.5 + 0.38 * cos(time * 0.35 + k * 2.6)
        return CGPoint(x: w * CGFloat(x), y: h * CGFloat(y))
    }
}

/// Tells you how to leave a desktop preview, with a ring counting down.
struct PreviewTag: View {
    var left: Double

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: 2)
                Circle().trim(from: 0, to: left / 20)
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16)
            Text("Preview").font(.system(size: 13, weight: .semibold))
            Text("Press any key or click to close").font(.system(size: 13)).opacity(0.7)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        .environment(\.colorScheme, .dark)
    }
}

struct LineView: View {
    var line: ShownLine
    var calm: Bool
    var energy: Double

    var body: some View {
        ZStack {
            ForEach(line.words) { item in
                let w = item.word
                let p = Motion.pose(w, line.age - w.time, calm: calm, energy: energy)
                Text(w.text)
                    .font(item.font)
                    .foregroundStyle(item.color)
                    .fixedSize()
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    .blur(radius: p.blur)
                    .scaleEffect(p.scale)
                    .rotationEffect(.degrees(w.tilt))
                    .opacity(p.opacity)
                    .position(x: w.x + p.x, y: w.y + p.y)
            }
        }
        .scaleEffect(1 + 0.3 * line.leaving)
        .blur(radius: 14 * line.leaving)
        .opacity(1 - line.leaving)
    }
}

struct SkyView: View {
    var scene: Scene60

    private struct Speck { var x: Double, y: Double, size: Double, rate: Double }
    private static let specks: [Speck] = {
        var d = Dice("specks")
        return (0..<150).map { _ in
            Speck(x: d.next(), y: d.next() * 0.86, size: d.range(1, 2.6), rate: d.range(0.4, 1.4))
        }
    }()

    private func color(_ tone: Int) -> Color {
        Theme.color(scene.theme.tones[tone % 3], maxSaturation: 0.35, brightness: 1)
    }

    var body: some View {
        ZStack {
            Canvas { g, size in
                drawSpecks(&g, size)
                drawFinished(&g)
                for chain in scene.current { drawChain(chain, &g) }
            }
            ForEach(scene.skyWords) { w in
                Text(w.text)
                    .font(w.font)
                    .foregroundStyle(Theme.color(scene.theme.tones[w.tone % 3], maxSaturation: 0.18, brightness: 1))
                    .fixedSize()
                    .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
                    .scaleEffect(w.scale)
                    .opacity(w.opacity)
                    .position(x: w.x, y: w.y)
            }
        }
    }

    private func drawSpecks(_ g: inout GraphicsContext, _ size: CGSize) {
        for (i, s) in SkyView.specks.enumerated() {
            let glow: Double = 0.2 + 0.4 * abs(sin(scene.time * s.rate + Double(i)))
            let x: Double = (s.x * Double(size.width) + scene.time * 2 * s.rate)
                .truncatingRemainder(dividingBy: Double(size.width))
            let box = CGRect(x: x, y: s.y * Double(size.height), width: s.size, height: s.size)
            g.fill(Path(ellipseIn: box), with: .color(.white.opacity(glow)))
        }
    }

    /// Finished lines are drawn together, one colour at a time, to keep a full sky cheap.
    private func drawFinished(_ g: inout GraphicsContext) {
        for tone in 0..<3 {
            var links = Path(), stars = Path()
            for chain in scene.finished where chain.tone % 3 == tone {
                if chain.points.count > 1 { links.addLines(chain.points) }
                for (i, p) in chain.points.enumerated() {
                    let r: CGFloat = i % 3 == 0 ? 2.6 : 1.8
                    stars.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                }
            }
            g.stroke(links, with: .color(color(tone).opacity(0.28)), lineWidth: 0.8)
            g.fill(stars, with: .color(color(tone).opacity(0.8)))
        }
    }

    private func drawChain(_ chain: StarChain, _ g: inout GraphicsContext) {
        let tint = color(chain.tone)
        for i in chain.points.indices where chain.lit[i] > 0 {
            let p = chain.points[i], lit = chain.lit[i]
            if i > 0 {
                let q = chain.points[i - 1]
                var link = Path()
                link.move(to: q)
                link.addLine(to: CGPoint(x: q.x + (p.x - q.x) * CGFloat(lit), y: q.y + (p.y - q.y) * CGFloat(lit)))
                g.stroke(link, with: .color(tint.opacity(0.6)), lineWidth: 1.3)
            }
            let pulse: Double = 3.4 + 1.2 * sin(scene.time * 2 + Double(i)) + 11 * chain.flash[i]
            let r = CGFloat(pulse * 4)
            let glow = Gradient(stops: [.init(color: .white.opacity(lit), location: 0),
                                        .init(color: tint.opacity(0.9 * lit), location: 0.2),
                                        .init(color: tint.opacity(0), location: 1)])
            g.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                   with: .radialGradient(glow, center: p, startRadius: 0, endRadius: r))
        }
    }
}

struct LyricsView: View {
    @ObservedObject var display: Display

    /// Where Classy chaos may put words, as fractions of the screen: below the clock, above the password field.
    nonisolated static func area(textSize: Double) -> CGRect {
        let w = 0.88 * min(1, textSize), h = 0.43 * textSize
        return CGRect(x: 0.5 - w / 2, y: 0.485 - h / 2, width: w, height: h)
    }

    var body: some View {
        let s = display.scene
        let shake = CGSize(width: sin(s.time * 70) * 5 * s.impact, height: cos(s.time * 83) * 4 * s.impact)
        GeometryReader { geo in
            let w: CGFloat = geo.size.width
            let h: CGFloat = geo.size.height
            ZStack {
                if s.style == .melt || s.style == .fog {
                    melt(s, w, h)
                } else if s.style == .bass || s.style == .painting, let img = s.style == .bass ? s.bassImage : s.paint {
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: w, height: h)
                        .clipped()
                } else if s.style == .picture {
                    PictureBackdrop(picture: s.picture, theme: s.theme, dim: s.pictureDim, time: s.time)
                } else {
                    ThemeWash(theme: s.theme, time: s.time, impact: s.impact,
                              darken: s.style == .constellation ? 0.4 : 0.08, showsCover: s.style == .chaos)
                        .id(s.theme.id)
                        .transition(.opacity)
                }
                Group {
                    switch s.style {
                    case .melt, .fog, .painting: EmptyView()
                    case .bass:
                        if let b = s.bass { BassView(frame: b, width: w, height: h) }
                    case .stardust: dust(s)
                    case .constellation: SkyView(scene: s)
                    default: chaos(s, w, h).offset(shake)
                    }
                }
                .opacity(s.lyricsIn)
                .blur(radius: 10 * (1 - s.lyricsIn))
                ClockView(day: s.day, clock: s.clock, height: h, design: [.melt, .bass, .fog, .painting, .picture].contains(s.style) ? .default : .serif,
                          style: s.clockStyle)
                    .position(x: w / 2, y: h * CGFloat(ClockView.centre(s.clockStyle)))
                if let left = s.previewLeft {
                    PreviewTag(left: left).position(x: w / 2, y: 46)
                }
                Text(s.caption)
                    .font(Typeface.swiftUI(size: h * 0.026, italic: true))
                    .foregroundStyle(.white.opacity(0.7))
                    .shadow(color: .black.opacity(0.4), radius: 5)
                    .lineLimit(1)
                    .frame(width: w * 0.7)
                    .opacity(s.lyricsIn)
                    .position(x: w / 2, y: h * CGFloat(s.captionY))
            }
            .opacity(s.fade)
        }
        .animation(.easeInOut(duration: 1.5), value: s.theme.id)
    }

    private func chaos(_ s: Scene60, _ w: CGFloat, _ h: CGFloat) -> some View {
        ZStack {
            ForEach(s.lines) { line in
                LineView(line: line, calm: s.calm, energy: s.energy)
                    .frame(width: w * s.area.width, height: h * s.area.height)
                    .position(x: w * s.area.midX, y: h * s.area.midY)
            }
        }
    }

    private func melt(_ s: Scene60, _ w: CGFloat, _ h: CGFloat) -> some View {
        ZStack {
            if let under = s.meltUnder { Image(decorative: under, scale: 1).resizable() }
            if let picture = s.melt { Image(decorative: picture, scale: 1).resizable().opacity(s.meltIn) }
        }
        .frame(width: w, height: h)
        .mask(ThemeWash(theme: s.theme, time: 0, impact: 0).strength(w, h))
    }

    private func dust(_ s: Scene60) -> some View {
        ZStack {
            ForEach(s.glyphs) { glyph in
                Image(decorative: glyph.image, scale: 2)
                    .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
                    .opacity(glyph.opacity)
                    .position(x: glyph.x, y: glyph.y)
            }
            if let picture = s.dust {
                Image(decorative: picture, scale: 1).resizable()
            }
        }
    }
}

// MARK: - First launch

struct WelcomeView: View {
    @ObservedObject var options: Options
    @ObservedObject var display: Display
    var askMusic: () -> Void
    var askSound: () -> Void
    var preview: () -> Void
    var done: () -> Void
    @State private var step = 0
    @State private var askedMusic = false
    @State private var askedSound = false

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Group {
                switch step {
                case 0: intro
                case 1: permissions
                default: tryIt
                }
            }
            .frame(maxWidth: .infinity, minHeight: 250, alignment: .top)
            HStack {
                if step > 0 { Button("Back") { step -= 1 } }
                Spacer()
                Text("\(step + 1) of 3").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(step < 2 ? "Continue" : "Start Using Muséa") {
                    if step < 2 { step += 1 } else { done() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 540)
    }

    private var intro: some View {
        VStack(spacing: 12) {
            Text("Welcome to Muséa").font(.largeTitle.weight(.semibold))
            Text("When a song plays in Apple Music or Spotify and you lock your Mac, Muséa shows its lyrics on your lock screen, in time with the music.")
                .multilineTextAlignment(.center)
            Text("To find lyrics and covers, Muséa looks up the song's title and artist online. Everything else stays on your Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Two quick permissions").font(.title2.weight(.semibold)).frame(maxWidth: .infinity)
            permission("Apple Music and Spotify", "To see which song is playing and how far in it is.",
                       askedMusic ? "If macOS asks, click OK." : nil) {
                askedMusic = true
                askMusic()
            }
            permission("Your Mac's sound", "To hear the drums, so Melt moves with the beat. Nothing is recorded or sent.",
                       askedSound ? "If macOS asks, click Allow." : nil) {
                askedSound = true
                askSound()
            }
            Toggle("Open Muséa when I log in", isOn: $options.opensAtLogin)
                .onChange(of: options.opensAtLogin) { _, on in options.setOpensAtLogin(on) }
            Text("You can change all of this later in System Settings > Privacy & Security.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func permission(_ title: String, _ why: String, _ note: String?, _ ask: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(why).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let note { Text(note).font(.callout).foregroundStyle(.tint) }
            }
            Spacer()
            Button("Allow", action: ask)
        }
    }

    private var tryIt: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Try it").font(.title2.weight(.semibold)).frame(maxWidth: .infinity)
            Text("1. Play a song in Apple Music or the Spotify desktop app. (Spotify's web player in a browser can't be followed.)")
                .fixedSize(horizontal: false, vertical: true)
            Text("2. Lock your Mac with Control + Command + Q.")
            Text("3. Watch the lyrics. Touch the keyboard or trackpad to unlock as usual.")
            HStack {
                Button("Preview for 20 Seconds", action: preview)
                Text("Shows it here, without locking.").font(.callout).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            Text("Muséa lives in your menu bar, as a small circle with a wave. Click it to change the style, fix a song's lyrics timing or pause Muséa.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension Typeface {
    /// Draws one bold word into a picture and lists points inside its letters, for Stardust.
    static func stamp(_ w: RowWord) -> (glyph: Glyph, points: [Dot])? {
        let text = NSAttributedString(string: w.text, attributes: [
            .font: font(size: w.size, key: true, italic: false), .foregroundColor: NSColor.white
        ])
        let box = text.size()
        let pad: CGFloat = 8
        let wide = Int(((box.width + pad * 2) * 2).rounded(.up)), tall = Int(((box.height + pad * 2) * 2).rounded(.up))
        guard wide > 0, tall > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: wide * tall * 4)
        let image: CGImage? = bytes.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let g = CGContext(data: buffer.baseAddress, width: wide, height: tall, bitsPerComponent: 8,
                                    bytesPerRow: wide * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            g.scaleBy(x: 2, y: 2)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
            text.draw(at: NSPoint(x: pad, y: pad))
            NSGraphicsContext.restoreGraphicsState()
            return g.makeImage()
        }
        guard let image else { return nil }
        let left = w.x - Double(wide) / 4, top = w.y - Double(tall) / 4
        var points: [Dot] = []
        for y in stride(from: 0, to: tall, by: 2) {
            for x in stride(from: 0, to: wide, by: 2) where bytes[(y * wide + x) * 4 + 3] > 130 {
                points.append(Dot(x: Float(left + Double(x) / 2), y: Float(top + Double(y) / 2), delay: Float(w.time)))
            }
        }
        return (Glyph(id: w.index, image: image, x: w.x, y: w.y, time: w.time), points)
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let display = Display()
    private let options = Options()
    private var control: NSWindow?
    private var welcome: NSWindow?
    private let updater = Updater()
    private let nowPlaying = NowPlaying()
    private let floating = FloatingLyrics()
    private let lockControls = LockControls()
    private var controlsShown = 0.0
    private var picture: (stamp: Double, image: CGImage?)?
    private var fontItems: [NSMenuItem] = []
    private var clockItems: [NSMenuItem] = []
    private let floatingItem = NSMenuItem(title: "Floating Lyrics", action: nil, keyEquivalent: "")
    private var tickTimer: Timer?
    private var menuOpen = false
    private var iconPhase = 0.0, iconSwell = 0.0, iconLine = -1
    private var iconBeat = Date.distantPast
    private var iconStill = false
    private var watching: AnyCancellable?
    private var headerView: NSView?
    let recents = Recents()
    private let nav = Navigator()
    private var watchingPage: AnyCancellable?
    private var screensAsleep = false
    private var drawEvery = 1.0 / 60
    private var styleItems: [NSMenuItem] = []
    private let pauseItem = NSMenuItem(title: "Pause Muséa", action: nil, keyEquivalent: "")
    private let timingLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var timingItems: [NSMenuItem] = []
    private var layer: LockLayer?
    private var window: NSWindow?
    private var statusItem: NSStatusItem!
    private let statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")

    private var song: Song?
    private var leaving: (title: String, artist: String, lines: [LyricLine], pos: Double, at: Date)?
    private var songChangedAt = Date.distantPast
    private var heardFromMusic = false        // the current player has broadcast at least once
    private var player = Player.music
    private var spotifyTrack = ""
    private var lines: [LyricLine] = []
    private var clock = PlayClock()
    private var lyricsTask: Task<Void, Never>?
    private var themeTask: Task<Void, Never>?
    private var songTheme = Theme.blank      // from the song's cover
    private var themeCount = 0
    /// What the styles draw from. The song's own cover, unless Your picture is chosen.
    private var theme: Theme {
        if options.pictureBehind, let pictureTheme, pictureTheme.key == pictureKey { return pictureTheme.theme }
        return songTheme
    }
    private var pictureTheme: (key: String, theme: Theme)?
    private var makingPicture = ""
    private var pictureKey: String { "\(options.pictureStamp)|\(screenSize.width)x\(screenSize.height)" }

    /// Gets your picture ready for the styles, in the background, whenever it or the screen changes.
    private func preparePictureTheme() {
        guard options.pictureBehind, OwnPicture.exists else { return }
        let key = pictureKey
        guard pictureTheme?.key != key, makingPicture != key else { return }
        makingPicture = key
        let screen = screenSize
        Task.detached(priority: .userInitiated) {
            let art = OwnPicture.image(maxPixel: 2400).flatMap { Artwork.picture($0, screen: screen) }
            await MainActor.run { [weak self] in
                guard let self, self.makingPicture == key else { return }
                // On failure makingPicture keeps the key, so it isn't tried again until the picture changes.
                guard let art else { log("your picture: could not prepare it for the styles"); return }
                self.makingPicture = ""
                self.themeCount += 1
                self.pictureTheme = (key, Theme(id: self.themeCount, art: art.blurred, cover: art.cover, tones: art.tones,
                                                dots: art.dots, photoSoft: art.photoSoft, photoClear: art.photoClear,
                                                meltShare: art.meltShare))
                log("your picture: ready behind the styles")
            }
        }
    }

    // What is being shown: the real song, or the sample while no music plays.
    private var stageTitle = "", stageArtist = ""
    private var stageLines: [LyricLine] = []
    // Lines already laid out. Emptied whenever something that affects them changes.
    private var layoutKey = ""
    private var ready: [Int: [ReadyWord]] = [:]
    private var rows: [Int: [RowWord]] = [:]
    private var dust: [Int: (dots: [Dot], glyphs: [Glyph])] = [:]
    private var slots: [(x: Double, y: Double)] = []
    private let painter = DustPainter()
    private let liquid = MeltPainter()
    private let ear = BeatEar()
    private var earOn = false, earWide = false
    private var earSince = Date()
    private var meltNow: MeltLine?, meltBefore: MeltLine?
    private let bassPainter = BassPainter()
    private var canvas: PaintCanvas?
    private var bassKey = "", bassText = "", bassLeaving = "", bassID = 0, bassLeftAt = -9.0
    private var meltTheme = -1
    private var meltFlow = 11.0
    private var meltLast: CGImage?, meltUnder: CGImage?
    private var meltChanged = Date.distantPast
    private var meltScale = 1.5                     // picture detail on the lock screen, lowered if drawing is slow
    private let started = Date()
    private var lastDraw = Date()
    private var flow = 0.0                          // background time, which the speed slider stretches
    private var drawCount = 0, drawSeconds = 0.0
    private var shownAt = Date()
    private var quietSince: Date?                   // when the music stopped or paused
    private var aside = 0.0                         // 1 while we have stepped aside for unlocking
    private var sawInput = false
    private let dayFormat = AppDelegate.format("EEEEdMMMM")
    private let timeFormat = AppDelegate.format("jmm")
    private var screenSize = CGSize(width: 1440, height: 900)

    private var previewing = false
    private var reading = false
    private var readAgain = false
    private var drawTimer: Timer?
    private var readTimer: Timer?
    private var previewTimer: Timer?
    private var awake: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("started on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        buildMenu()
        layer = LockLayer()
        if layer == nil { log("lock layer: NOT AVAILABLE on this macOS") }

        let center = DistributedNotificationCenter.default()
        for p in Player.allCases {
            center.addObserver(self, selector: #selector(musicChanged(_:)), name: p.notification, object: nil,
                               suspensionBehavior: .deliverImmediately)
        }
        center.addObserver(self, selector: #selector(screenLocked),
                           name: Notification.Name("com.apple.screenIsLocked"), object: nil,
                           suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(screenUnlocked),
                           name: Notification.Name("com.apple.screenIsUnlocked"), object: nil,
                           suspensionBehavior: .deliverImmediately)
        let work = NSWorkspace.shared.notificationCenter
        work.addObserver(self, selector: #selector(screensSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        work.addObserver(self, selector: #selector(screensWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(powerChanged),
                                               name: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil)
        screenSize = NSScreen.screens.first?.frame.size ?? screenSize
        display.screen = screenSize
        // Stay quiet when macOS opens the app at login.
        let atLogin = options.opensAtLogin && ProcessInfo.processInfo.systemUptime < 300
        if !UserDefaults.standard.bool(forKey: "welcomed") {
            openWelcome()
        } else if !atLogin {
            openControl()
        }
        readMusic()
        updater.start()
        nowPlaying.control = { [weak self] action in self?.control(action) }
        watching = options.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshTimers(); self?.applyMode() }
        }
        watchingPage = nav.$page.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshTimers() }
        }
    }

    // MARK: First launch

    @objc private func openWelcome() {
        if welcome == nil {
            let view = WelcomeView(options: options, display: display,
                                   askMusic: { [weak self] in self?.askForMusic() },
                                   askSound: { [weak self] in self?.askForSound() },
                                   preview: { [weak self] in self?.startPreview() },
                                   done: { [weak self] in self?.finishWelcome() })
            let hosting = NSHostingView(rootView: view)
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Welcome to Muséa"
            w.isReleasedWhenClosed = false
            w.contentView = hosting
            w.center()
            welcome = w
        }
        welcome?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func finishWelcome() {
        UserDefaults.standard.set(true, forKey: "welcomed")
        welcome?.close()
        openControl()
    }

    /// Asking Music anything makes macOS show its permission message.
    /// Asking each player anything makes macOS show its permission message.
    private func askForMusic() {
        let running = Player.allCases.filter(\.running)
        if running.isEmpty {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Music.app"),
                                               configuration: NSWorkspace.OpenConfiguration())
        }
        let wait: Double = running.isEmpty ? 3 : 0
        for p in running.isEmpty ? [Player.music] : running {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + wait) { _ = p.read() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait + 1) { self.readMusic() }
    }

    /// Listening briefly makes macOS show its permission message for sound.
    private func askForSound() {
        ear.start(music: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if !self.earOn { self.ear.stop() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openControl()
        return true
    }

    // MARK: App window

    @objc private func openControl() {
        if control == nil {
            let actions = AppActions(
                preview: { [weak self] in self?.startPreview() },
                welcome: { [weak self] in self?.openWelcome() },
                checkUpdates: { [weak self] in self?.checkForUpdates() },
                feedback: { [weak self] in self?.sendFeedback() },
                remove: { [weak self] in self?.removeApp() })
            let view = AppWindow(options: options, display: display, now: nowPlaying, recents: recents, nav: nav, actions: actions)
            let hosting = NSHostingView(rootView: view)
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: 1180, height: 720)),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Muséa"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.backgroundColor = .windowBackgroundColor
            w.contentMinSize = NSSize(width: 940, height: 600)
            w.isReleasedWhenClosed = false
            w.contentView = hosting
            w.delegate = self
            w.setFrameAutosaveName("MuseaApp")
            if !w.setFrameUsingName("MuseaApp") { w.center() }
            control = w
            applyMode()
        }
        control?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshTimers()
        readMusic()
        tick()
    }

    /// Opens the app window on a given page, from the menu bar.
    private func openPage(_ page: Page) {
        nav.page = page
        openControl()
    }

    private func applyMode() {
        switch options.mode {
        case .auto: control?.appearance = nil
        case .light: control?.appearance = NSAppearance(named: .aqua)
        case .dark: control?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// Opens a new GitHub issue with the version, macOS and the end of the log filled in.
    @objc private func sendFeedback() {
        let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Musea.log")
        let tail = ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: false).suffix(60).joined(separator: "\n")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let body = """
        **What happened?**


        **What did you expect?**


        ---
        Muséa \(version) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        <details><summary>Recent log</summary>

        ```
        \(tail)
        ```
        </details>
        """
        var c = URLComponents(string: "https://github.com/KshitijDhariwal/musea/issues/new")!
        c.queryItems = [URLQueryItem(name: "title", value: "Feedback: "), URLQueryItem(name: "body", value: body)]
        if let url = c.url { NSWorkspace.shared.open(url) }
        log("feedback: opened a GitHub issue")
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { self.refreshTimers() }
    }

    private func refreshTimers() {
        let needed = (window != nil || (control?.isVisible == true && nav.page == .now)) && !screensAsleep
        if needed, drawTimer == nil {
            lastDraw = Date()
            drawEvery = saving() ? 1.0 / 30 : 1.0 / 60
            if drawEvery > 1.0 / 60 { log("battery saver: drawing 30 times a second") }
            drawTimer = startTimer(every: drawEvery, #selector(draw))
        } else if !needed, drawTimer != nil {
            drawTimer?.invalidate(); drawTimer = nil
            followBeat(false)
        }
        // Floating lyrics also need the position checked now and then, in case of a skip.
        let reading = needed || (options.floating && song != nil)
        if reading, readTimer == nil {
            readTimer = startTimer(every: 3, #selector(readMusic))
        } else if !reading {
            readTimer?.invalidate(); readTimer = nil
        }
        refreshTick()
    }

    private static func format(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    // MARK: Menu

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = MenuIcon.image(phase: 0, swell: 0, moving: false)
        statusItem.button?.toolTip = "Muséa"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        let header = NSHostingView(rootView: MenuHeader(now: nowPlaying))
        header.frame = NSRect(origin: .zero, size: header.fittingSize)
        statusLine.view = header
        headerView = header
        menu.addItem(statusLine)
        menu.addItem(.separator())

        func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let made = NSMenuItem(title: title, action: action, keyEquivalent: key)
            made.target = self
            return made
        }
        menu.addItem(item("Open Muséa…", #selector(openControl), ","))
        menu.addItem(item("Preview for 20 Seconds", #selector(startPreview)))
        pauseItem.action = #selector(togglePause)
        pauseItem.target = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())

        let styleMenu = NSMenu()
        styleItems = LyricStyle.allCases.map { style in
            let made = item(style.name, #selector(pickStyle(_:)))
            made.representedObject = style.rawValue
            styleMenu.addItem(made)
            return made
        }
        let styleRoot = NSMenuItem(title: "Style", action: nil, keyEquivalent: "")
        styleRoot.submenu = styleMenu
        menu.addItem(styleRoot)

        let timingMenu = NSMenu()
        timingMenu.autoenablesItems = false
        timingLabel.isEnabled = false
        timingMenu.addItem(timingLabel)
        timingMenu.addItem(.separator())
        timingItems = [item("Show Lyrics Earlier", #selector(lyricsEarlier)),
                       item("Show Lyrics Later", #selector(lyricsLater)),
                       item("Reset for This Song", #selector(lyricsReset))]
        for made in timingItems { timingMenu.addItem(made) }
        let timingRoot = NSMenuItem(title: "Lyrics Timing", action: nil, keyEquivalent: "")
        timingRoot.submenu = timingMenu
        menu.addItem(timingRoot)

        func choices(_ title: String, _ list: [(String, String)], _ action: Selector) -> (NSMenuItem, [NSMenuItem]) {
            let sub = NSMenu()
            let made = list.map { name, raw -> NSMenuItem in
                let one = item(name, action)
                one.representedObject = raw
                sub.addItem(one)
                return one
            }
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            root.submenu = sub
            return (root, made)
        }
        let fonts = choices("Font", LyricFont.allCases.map { ($0.name, $0.rawValue) }, #selector(pickFont(_:)))
        fontItems = fonts.1
        menu.addItem(fonts.0)
        let clocks = choices("Clock", ClockStyle.allCases.map { ($0.name, $0.rawValue) }, #selector(pickClock(_:)))
        clockItems = clocks.1
        menu.addItem(clocks.0)
        floatingItem.action = #selector(toggleFloating)
        floatingItem.target = self
        menu.addItem(floatingItem)
        menu.addItem(.separator())

        menu.addItem(item("Settings…", #selector(openSettingsPage)))
        menu.addItem(item("Welcome Guide", #selector(openWelcome)))
        menu.addItem(item("Send Feedback…", #selector(sendFeedback)))
        menu.addItem(item("Check for Updates…", #selector(checkForUpdates)))
        menu.addItem(item("About Muséa", #selector(showAbout)))
        menu.addItem(item("Remove Muséa…", #selector(removeApp)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Muséa", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in fontItems { item.state = (item.representedObject as? String) == options.font.rawValue ? .on : .off }
        for item in clockItems { item.state = (item.representedObject as? String) == options.clockStyle.rawValue ? .on : .off }
        floatingItem.state = options.floating ? .on : .off
        tick()
        if let headerView { headerView.setFrameSize(headerView.fittingSize) }
        for item in styleItems {
            item.state = (item.representedObject as? String) == options.style.rawValue ? .on : .off
        }
        pauseItem.title = options.enabled ? "Pause Muséa" : "Resume Muséa"
        timingLabel.title = song == nil ? "No song playing" : "This song: " + options.nudgeText
        for item in timingItems { item.isEnabled = song != nil }
        timingItems.last?.isEnabled = song != nil && options.nudge != 0
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        refreshTick()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
    }

    @objc private func pickFont(_ sender: NSMenuItem) {
        if let font = LyricFont(rawValue: sender.representedObject as? String ?? "") { options.font = font }
    }

    @objc private func pickClock(_ sender: NSMenuItem) {
        if let style = ClockStyle(rawValue: sender.representedObject as? String ?? "") { options.clockStyle = style }
    }

    @objc private func toggleFloating() {
        options.floating.toggle()
    }

    // MARK: Now playing, the menu bar icon and floating lyrics

    /// Starts the light 15-a-second tick when something needs it. It stops itself.
    private func refreshTick() {
        guard tickTimer == nil, tickWanted() else { return }
        tickTimer = startTimer(every: 1.0 / 15, #selector(tick))
    }

    private func tickWanted() -> Bool {
        (song != nil && clock.playing) || menuOpen || options.floating && song != nil || control?.isVisible == true
    }

    @objc private func tick() {
        let now = Date()
        let pos = clock.position(now) + options.nudge
        let index = LRC.index(in: lines, at: pos)
        let text = index.map { lines[$0].text } ?? ""
        let playing = song != nil && clock.playing

        let n = nowPlaying
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<NowPlaying, T>, _ value: T) {
            if n[keyPath: path] != value { n[keyPath: path] = value }
        }
        set(\.title, song?.cleanTitle ?? "")
        set(\.artist, song?.artist ?? "")
        set(\.source, song == nil ? "" : player.name)
        set(\.playing, playing)
        set(\.hasLyrics, !lines.isEmpty)
        set(\.length, song?.duration ?? 0)
        set(\.status, display.status)
        let shownTime = (pos - options.nudge).rounded(.down)
        if menuOpen || abs(n.elapsed - shownTime) >= 1 { set(\.elapsed, shownTime) }
        if n.lineID != (index ?? -1) || n.line != text {
            n.lineID = index ?? -1
            n.line = text
        }
        if n.cover !== songTheme.cover { n.cover = songTheme.cover }
        let tint = Theme.color(songTheme.tones[0], maxSaturation: 0.55, brightness: 0.85)
        if n.tint != tint { n.tint = tint }

        // The icon flows while music plays and swells on each line, or on each real beat when one is heard.
        if playing {
            if let index, index != iconLine, !text.isEmpty { iconSwell = 1 }
            iconLine = index ?? -1
            if earOn, let last = ear.heard().beats.last, last.at > iconBeat {
                iconBeat = last.at
                iconSwell = max(iconSwell, min(1, last.strength))
            }
            iconPhase += 0.22 + 0.3 * iconSwell
            iconSwell *= 0.86
            statusItem.button?.image = MenuIcon.image(phase: iconPhase, swell: iconSwell, moving: true)
            iconStill = false
        } else if !iconStill {
            statusItem.button?.image = MenuIcon.image(phase: 0, swell: 0, moving: false)
            iconStill = true
        }

        let wantFloat = options.floating && playing && !lines.isEmpty && window == nil
        floating.update(want: wantFloat, now: n) { [weak self] in self?.options.floating = false }

        if !tickWanted() {
            tickTimer?.invalidate()
            tickTimer = nil
            floating.update(want: false, now: n) {}
            if !iconStill {
                statusItem.button?.image = MenuIcon.image(phase: 0, swell: 0, moving: false)
                iconStill = true
            }
        }
    }

    @objc private func pickStyle(_ sender: NSMenuItem) {
        if let style = LyricStyle(rawValue: sender.representedObject as? String ?? "") { options.style = style }
    }

    @objc private func togglePause() {
        options.enabled.toggle()
        log(options.enabled ? "resumed" : "paused")
        if !options.enabled && window != nil && !previewing { hide() }
    }

    @objc private func lyricsEarlier() { options.shiftLyrics(0.25) }
    @objc private func lyricsLater() { options.shiftLyrics(-0.25) }
    @objc private func lyricsReset() { options.shiftLyrics(-options.nudge) }

    @objc private func openSettingsPage() { openPage(.settings) }

    @objc private func checkForUpdates() {
        Task { await updater.check(quietly: false) }
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSAttributedString(
            string: "By KshitijDhariwal · github.com/KshitijDhariwal/musea\n\nLyrics from LRCLIB. Covers from Apple Music and Spotify. Lock screen window technique from SkyLightWindow by Lakr233 (MIT License).",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Muséa",
            .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            .version: "",
            .credits: credits
        ])
    }

    /// Deletes the app, its settings, its log and its permissions, after asking.
    @objc private func removeApp() {
        NSApp.activate(ignoringOtherApps: true)
        let ask = NSAlert()
        ask.messageText = "Remove Muséa?"
        ask.informativeText = "This deletes the Muséa app, its settings, its log and its permissions. Your music isn't touched."
        ask.alertStyle = .warning
        ask.addButton(withTitle: "Remove")
        ask.addButton(withTitle: "Cancel")
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        log("removing Muséa")
        hide()
        ear.stop()
        try? SMAppService.mainApp.unregister()
        let id = Bundle.main.bundleIdentifier ?? "local.musea"
        UserDefaults.standard.removePersistentDomain(forName: id)
        UserDefaults.standard.removePersistentDomain(forName: "local.locklyrics")
        let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        for name in ["Musea.log", "LockLyrics.log"] {
            try? FileManager.default.removeItem(at: logs.appendingPathComponent(name))
        }
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "All", id]
        try? reset.run()
        reset.waitUntilExit()
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func setStatus(_ text: String) {
        guard display.status != text else { return }
        display.status = text
        log("status: \(text)")
    }

    // MARK: Music

    @objc private func musicChanged(_ note: Notification) {
        let from: Player = note.name == Player.spotify.notification ? .spotify : .music
        let heard = from.parse(note.userInfo ?? [:])
        log("heard \(from.name): \(heard.state) \(heard.song?.title ?? "")")
        if from == .spotify, !heard.trackID.isEmpty { spotifyTrack = heard.trackID }
        if from != player {
            // The other app only takes over when it starts playing.
            guard heard.state == "playing" else { return }
            log("now following \(from.name)")
            player = from
            heardFromMusic = false
        }
        heardFromMusic = true
        if heard.state == "stopped" {
            setSong(nil)
            clock = PlayClock()
            refreshAwake()
            return
        }
        if let new = heard.song { setSong(new) }
        let now = Date()
        clock = PlayClock(base: heard.position ?? clock.position(now), at: now, playing: heard.state == "playing")
        refreshAwake()
        readMusic()
    }

    @objc private func readMusic() {
        if earOn { ear.followOutput() }
        if reading { readAgain = true; return }
        if !player.running && player.other.running {
            player = player.other
            heardFromMusic = false
        }
        guard player.running else {
            if song == nil { setStatus("Play a song in Apple Music or Spotify") }
            return
        }
        reading = true
        let songWhenAsked = song, who = player
        DispatchQueue.global(qos: .userInitiated).async {
            let result = who.read()
            DispatchQueue.main.async {
                self.reading = false
                self.apply(result.reading, error: result.error, askedFor: songWhenAsked, from: who)
                if self.readAgain { self.readAgain = false; self.readMusic() }
            }
        }
    }

    private func apply(_ r: MusicReading?, error: String, askedFor: Song?, from: Player) {
        guard from == player else { return }
        guard let r else {
            log("could not read \(from.name): \(error)")
            if error.contains("-1743") && from == .music {
                setStatus("Allow \(from.name) in System Settings > Privacy & Security > Automation")
            }
            return
        }
        // Music can report an old or missing track for streamed songs,
        // so the app's own broadcasts win once one has arrived.
        if !heardFromMusic, let name = r.name {
            setSong(Song(title: name, artist: r.artist ?? "", album: r.album ?? "", duration: r.duration ?? 0))
        } else if askedFor != song {
            return   // the song changed while we were asking
        }
        if song == nil { setStatus("Play a song in Apple Music or Spotify") }
        let playing = r.state == "playing"
        if let pos = r.pos, let t = r.t {
            clock = PlayClock(base: pos, at: Date(timeIntervalSince1970: t / 1000), playing: playing)
        } else {
            let now = Date()
            clock = PlayClock(base: clock.position(now), at: now, playing: playing)
        }
        refreshAwake()
    }

    private func setSong(_ new: Song?) {
        guard new != song else { return }
        // Keep the old song's words a moment, so they can sink before the new one rises.
        if let old = song, new != nil {
            let now = Date()
            leaving = (title: old.cleanTitle, artist: old.artist, lines: lines,
                       pos: clock.position(now) + options.nudge, at: now)
        } else {
            leaving = nil
        }
        songChangedAt = Date()
        song = new
        options.useSong(new.map { $0.title + "|" + $0.artist } ?? "")
        lines = []
        clock = PlayClock(base: 0, at: Date(), playing: clock.playing)
        lyricsTask?.cancel()
        themeTask?.cancel()
        guard let new else { setStatus("Play a song in Apple Music or Spotify"); return }
        setStatus("Finding lyrics: \(new.title)")
        lyricsTask = Task { [weak self] in
            let (found, kind) = await Lyrics.find(new)
            guard let self, !Task.isCancelled, self.song == new else { return }
            self.lines = found
            switch kind {
            case .timed: self.setStatus("Ready: \(new.title) (\(found.count) lines)")
            case .plain: self.setStatus("Untimed lyrics: \(new.title)")
            case .none: self.setStatus("No lyrics found: \(new.title)")
            }
            self.recents.add(new, source: self.player.name, lyrics: kind.rawValue)
        }
        let source = player, track = spotifyTrack
        themeTask = Task { [weak self] in
            let art = await Artwork.find(new, from: source, spotifyTrack: track)
            guard let self, !Task.isCancelled, self.song == new else { return }
            self.themeCount += 1
            let id = self.themeCount
            if let art {
                self.songTheme = Theme(id: id, art: art.blurred, cover: art.cover, tones: art.tones, dots: art.dots,
                                   photoSoft: art.photoSoft, photoClear: art.photoClear, meltShare: art.meltShare)
            } else {
                self.songTheme = Theme.invented(id: id, title: new.title)
            }
        }
    }

    // MARK: Showing and hiding

    @objc private func screenLocked() {
        log("screen locked")
        guard options.enabled else { return }
        previewing = false
        show()
    }

    @objc private func screenUnlocked() {
        log("screen unlocked")
        hide()
    }

    @objc private func startPreview() {
        previewing = true
        show()
        previewTimer?.invalidate()
        previewTimer = Timer.scheduledTimer(timeInterval: 20, target: self, selector: #selector(endPreview),
                                            userInfo: nil, repeats: false)
    }

    @objc private func endPreview() {
        guard previewing else { return }
        previewing = false
        hide()
    }

    private func show() {
        hide()
        guard let screen = NSScreen.screens.first else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = !previewing   // on the lock screen, clicks and typing go to the real lock screen
        w.canBecomeVisibleWithoutLogin = true
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.level = NSWindow.Level(rawValue: Int(Int32.max) - 2)
        w.contentView = NSHostingView(rootView: LyricsView(display: display).ignoresSafeArea())
        w.setFrame(screen.frame, display: true)
        w.orderFrontRegardless()
        layer?.lift(w.windowNumber)
        window = w
        if options.lockControls && !previewing, let layer {
            lockControls.show(now: nowPlaying, screen: screen) { layer.lift($0) }
        }
        controlsShown = 0

        screenSize = screen.frame.size
        display.screen = screenSize
        display.windowPreview = false
        quietSince = nil
        aside = 0
        sawInput = false
        shownAt = Date()
        drawCount = 0
        drawSeconds = 0
        _ = ear.takeCount()
        draw()
        refreshTimers()
        readMusic()
        refreshAwake()
    }

    private func hide() {
        if window != nil, drawCount > 0 {
            if earOn { log("ear: \(ear.takeCount()) beats while showing, loudest \(ear.heard().loudest)") }
            log(String(format: "drew %d frames, %.1f ms each", drawCount, 1000 * drawSeconds / Double(drawCount)))
        }
        window?.orderOut(nil)
        window = nil
        lockControls.close()
        display.windowPreview = true
        refreshTimers()
        refreshAwake()
    }

    // MARK: Battery saver

    @objc private func screensSlept() {
        log("displays asleep: pausing drawing")
        screensAsleep = true
        refreshTimers()
    }

    @objc private func screensWoke() {
        log("displays awake")
        screensAsleep = false
        refreshTimers()
    }

    @objc private func powerChanged() {
        DispatchQueue.main.async {
            self.drawTimer?.invalidate()
            self.drawTimer = nil
            self.refreshTimers()
        }
    }

    /// Running on battery, or in Low Power Mode, with the battery saver on.
    private func saving() -> Bool {
        guard options.batterySaver else { return false }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return true }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return kind == kIOPSBatteryPowerValue
    }

    private func startTimer(every seconds: Double, _ action: Selector) -> Timer {
        let t = Timer(timeInterval: seconds, target: self, selector: action, userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    /// Asks macOS to keep the display on, only while lyrics are showing and music is playing.
    private func refreshAwake() {
        refreshTick()
        let want = window != nil && clock.playing && options.keepAwake
        if want, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                                          reason: "Showing lyrics")
        } else if !want, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
    }

    private func lineLength(_ i: Int) -> Double {
        guard i >= 0, i < stageLines.count else { return 6 }
        let end = i + 1 < stageLines.count ? stageLines[i + 1].time : stageLines[i].time + 6
        return max(0.4, end - stageLines[i].time)
    }

    /// The song's own word times for line `i`, counted from the start of the line. Often empty.
    private func lineWords(_ i: Int) -> [Double] {
        guard i >= 0, i < stageLines.count else { return [] }
        return stageLines[i].words.map { $0 - stageLines[i].time }
    }

    private func lineText(_ i: Int) -> String {
        i >= 0 && i < stageLines.count ? stageLines[i].text : stageTitle
    }

    /// The line before `i` if it had words, otherwise -1, which stands for the song title or cover.
    private func lineBefore(_ i: Int) -> Int {
        i > 0 && !stageLines[i - 1].text.isEmpty ? i - 1 : -1
    }

    /// Classy chaos: a line scattered across the screen.
    private func words(_ index: Int) -> [ReadyWord] {
        if let done = ready[index] { return done }
        let area = LyricsView.area(textSize: options.textSize)
        let placed = Composer.place(lineText(index), lineLength: lineLength(index), given: lineWords(index),
                                    width: Double(screenSize.width * area.width),
                                    height: Double(screenSize.height * area.height),
                                    measure: Typeface.measure)
        let made = placed.enumerated().map { i, w -> ReadyWord in
            let color = w.key
                ? Theme.color(theme.tones[0], maxSaturation: 0.4, brightness: 1)
                : Theme.color(theme.tones[i % 3], maxSaturation: 0.16, brightness: 1)
            let font = Typeface.font(size: w.size, key: w.key, italic: w.italic)
            return ReadyWord(id: i, word: w, font: Font(font as CTFont), color: color)
        }
        ready[index] = made
        return made
    }

    /// Stardust and Song constellation: a line in centred rows.
    private func row(_ index: Int, sky: Bool) -> [RowWord] {
        if let done = rows[index] { return done }
        let w = Double(screenSize.width), h = Double(screenSize.height), scale = options.textSize
        let made = Rows.place(lineText(index), lineLength: lineLength(index), given: lineWords(index), centerX: w / 2,
                              centerY: h * (sky ? 0.53 : 0.5), maxWidth: w * (sky ? 0.66 : 0.86),
                              maxHeight: h * (sky ? 0.5 : 0.46) * min(1.1, scale),
                              size: h * (sky ? 0.115 : 0.165) * scale, spacing: sky ? 1.7 : 1.12) {
            Typeface.measure($0, !sky, false).0
        }
        rows[index] = made
        return made
    }

    private func dustShape(_ index: Int) -> (dots: [Dot], glyphs: [Glyph]) {
        if let done = dust[index] { return done }
        let w = Double(screenSize.width), h = Double(screenSize.height)
        var made: (dots: [Dot], glyphs: [Glyph]) = ([], [])
        if index >= 0 {
            var points: [Dot] = []
            for word in row(index, sky: false) {
                if let stamp = Typeface.stamp(word) {
                    made.glyphs.append(stamp.glyph)
                    points += stamp.points
                }
            }
            made.dots = painter.spread(over: points, seed: lineText(index))
        }
        if made.dots.isEmpty { made.dots = painter.cover(centerX: w / 2, centerY: h * 0.5, size: h * 0.46) }
        dust[index] = made
        return made
    }

    /// Fades our layer away while the keyboard or trackpad is in use, so unlocking looks normal.
    /// A preview on the desktop closes on any key or click, after a short moment.
    /// Shows the lock screen controls for a while after the mouse moves or a key is touched.
    private func controlsWanted(_ now: Date) -> Bool {
        guard song != nil else { return false }
        let kinds: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel]
        let idle = kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 1000
        return idle < 6 && idle < now.timeIntervalSince(shownAt) - 1
    }

    // MARK: Controlling the player

    private func control(_ action: Player.Action) {
        let who = player
        log("control: \(action.name) in \(who.name)\(window != nil && !previewing ? ", from the lock screen" : "")")
        guard who.running else { return }
        if case .seek(let t) = action {
            clock = PlayClock(base: t, at: Date(), playing: clock.playing)
            nowPlaying.elapsed = t.rounded(.down)
        }
        who.perform(action) { [weak self] in
            DispatchQueue.main.async { self?.readMusic() }
        }
    }

    private func previewTouched(_ now: Date) -> Bool {
        let kinds: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown]
        let idle = kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 1000
        return idle < now.timeIntervalSince(shownAt) - 0.6
    }

    private func stepAside(_ now: Date) -> Double {
        guard !previewing else { aside = 0; return 0 }
        // With the lock screen controls on, the mouse is for them: only typing (the password) moves the lyrics aside.
        let kinds: [CGEventType] = options.lockControls ? [.keyDown] : [.keyDown, .mouseMoved, .leftMouseDown, .scrollWheel]
        let idle = kinds.map {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0)
        }.min() ?? 1000
        // Ignore the key press that locked the Mac.
        let touched = idle < 4 && idle < now.timeIntervalSince(shownAt) - 1
        if touched && !sawInput { sawInput = true; log("input noticed, stepping aside") }
        aside += ((touched ? 1 : 0) - aside) * (touched ? 0.18 : 0.05)
        return aside < 0.004 ? 0 : aside
    }

    private func clockText(_ now: Date) -> (String, String) {
        let time = timeFormat.string(from: now)
            .replacingOccurrences(of: timeFormat.amSymbol ?? "AM", with: "")
            .replacingOccurrences(of: timeFormat.pmSymbol ?? "PM", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (dayFormat.string(from: now), time)
    }

    @objc private func draw() {
        let now = Date()
        // With no music, leave the normal lock screen alone. A pause fades back to it. The short
        // wait stops a flicker between songs.
        var presence = 1.0
        let onLock = window != nil && !previewing
        if onLock { lockControls.update(controlsWanted(now) ? 1 : 0) }
        if clock.playing || !onLock {
            if quietSince != nil { quietSince = nil; shownAt = now }
        } else {
            if quietSince == nil { quietSince = now }
            let quiet = now.timeIntervalSince(quietSince ?? now)
            presence = song == nil ? 0 : 1 - Motion.smooth((quiet - 0.8) / 1.5)
            if presence <= 0 {
                if display.scene.fade > 0 { display.scene = Scene60() }
                followBeat(false)
                return
            }
        }
        guard window != nil || control?.occlusionState.contains(.visible) == true else {
            followBeat(false)
            return
        }

        let sample = !onLock && (song == nil || !clock.playing)
        if display.sample != sample { display.sample = sample }
        stageTitle = sample ? "Muséa" : song?.cleanTitle ?? ""
        stageArtist = sample ? "Sample lyrics" : song?.artist ?? ""
        stageLines = sample ? Sample.lines : lines
        var pos = sample
            ? now.timeIntervalSince(started).truncatingRemainder(dividingBy: Sample.length)
            : clock.position(now) + options.nudge
        // Between songs: the old words sink for half a second, then the new song surfaces.
        let handover = now.timeIntervalSince(songChangedAt)
        var lyricsIn = 1.0
        if !sample, let old = leaving, handover < 0.5 {
            stageTitle = old.title
            stageArtist = old.artist
            stageLines = old.lines
            pos = old.pos + handover
            lyricsIn = 1 - Motion.smooth(handover / 0.5)
        } else if !sample, handover < 1.4 {
            lyricsIn = Motion.smooth((handover - 0.5) / 0.9)
        }
        if handover >= 0.5 { leaving = nil }
        let style = options.style.resolved(for: stageTitle)
        preparePictureTheme()
        let key = "\(sample)|\(stageTitle)|\(stageArtist)|\(lines.count)|\(theme.id)|\(style.rawValue)|\(options.textSize)|\(options.font.rawValue)|\(screenSize)|\(window != nil)|\(meltScale)"
        if key != layoutKey {
            layoutKey = key
            ready = [:]; rows = [:]; dust = [:]
            meltNow = nil; meltBefore = nil
            slots = Sky.slots(for: stageTitle, width: Double(screenSize.width), height: Double(screenSize.height))
        }

        if previewing, window != nil, previewTouched(now) {
            log("preview closed by the user")
            previewTimer?.invalidate()
            endPreview()
            return
        }

        var s = Scene60()
        s.style = style
        if previewing, window != nil {
            s.previewLeft = max(0, 20 - now.timeIntervalSince(shownAt))
        }
        s.lyricsIn = lyricsIn
        s.clockStyle = options.clockStyle
        s.theme = theme
        s.energy = options.energy
        s.area = LyricsView.area(textSize: options.textSize)
        s.calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if style == .picture {
            // Words over a photo stay classy: calmer than Classy chaos.
            s.energy *= 0.6
            if picture?.stamp != options.pictureStamp {
                let side = Int(max(screenSize.width, screenSize.height) * (NSScreen.screens.first?.backingScaleFactor ?? 2))
                picture = (options.pictureStamp, OwnPicture.image(maxPixel: min(5120, side)))
                log(picture?.image == nil ? "your picture: none chosen yet" : "your picture: loaded")
            }
            s.picture = picture?.image
            s.pictureDim = options.pictureDim
        }
        if s.calm { s.energy = min(s.energy, 0.3) }
        let step = min(0.1, now.timeIntervalSince(lastDraw))
        flow += step * options.speed * (s.calm ? 0.15 : 1)
        lastDraw = now
        s.time = flow
        if window != nil {
            s.fade = Motion.smooth(now.timeIntervalSince(shownAt) / 1.2) * presence * (1 - stepAside(now))
        } else {
            s.fade = 1
        }
        (s.day, s.clock) = clockText(now)

        // Each style starts a touch early, so words look on time once they have arrived.
        followBeat([.melt, .bass, .fog, .painting].contains(style) && options.followsBeat && clock.playing && song != nil)
        switch style {
        case .melt: composeMelt(&s, pos + 0.1, now: now, step: step, sample: sample)
        case .fog: composeMelt(&s, pos + 0.1, now: now, step: step, sample: sample, fog: true)
        case .bass: composeBass(&s, pos + 0.05, now: now, sample: sample)
        case .painting: composePainting(&s, pos + 0.1, now: now, step: step, sample: sample)
        case .stardust: composeDust(&s, pos + 0.45)
        case .constellation: composeSky(&s, pos + 0.2)
        default: composeChaos(&s, pos + 0.12)
        }
        display.scene = s
        drawCount += 1
        drawSeconds += Date().timeIntervalSince(now)
        if style == .melt || style == .fog, window != nil, drawCount == 90, meltScale > 1, drawSeconds / 90 > 0.011 {
            log("melt: using a lighter picture to stay smooth")
            meltScale = 1
        }
    }

    // MARK: Bass and Painting

    /// How hard the music is hitting right now: the last kick, or failing that the last word.
    private func punch(_ now: Date, sample: Bool, line: Int, age: Double) -> (kick: Double, punch: Double) {
        let beats = beatsNow(now, sample: sample, line: line, age: age)
        let last = beats.min { $0.age < $1.age }
        let kick = last?.age ?? 9
        let strength = min(1, last?.strength ?? 0)
        return (kick, exp(-kick * 7) * strength * min(1.3, 0.6 + options.beat * 1.6))
    }

    /// The words of line `i`, and when each starts after the line does.
    private func timedWords(_ i: Int) -> ([String], [Double]) {
        let list = lineText(i).split(separator: " ").map(String.init)
        guard i >= 0, !list.isEmpty else { return (list, list.map { _ in 0 }) }
        return (list, Composer.times(list, lineLength: lineLength(i), given: lineWords(i)))
    }

    /// Big words land one or two at a time, and every kick pushes the cover out.
    private func composeBass(_ s: inout Scene60, _ pos: Double, now: Date, sample: Bool) {
        let i = LRC.index(in: stageLines, at: pos)
        let line = i.map { stageLines[$0].text.isEmpty ? -1 : $0 } ?? -1
        let lineAge = pos - (i.map { stageLines[$0].time } ?? 0)
        var hit = punch(now, sample: sample, line: line, age: lineAge)
        var frame = BassFrame()
        let (list, times) = timedWords(line)
        var text = "", key = "", landed = 9.0
        if line >= 0, let k = times.lastIndex(where: { $0 <= lineAge + 0.03 }) {
            var shown = [list[k]]
            // Two quick short words land together.
            if k > 0, times[k] - times[k - 1] < 0.35, (list[k - 1] + list[k]).count <= 10 { shown = [list[k - 1], list[k]] }
            text = shown.joined(separator: " ")
            key = "\(line)-\(k)"
            landed = lineAge - times[k]
        } else if line < 0 {
            text = stageTitle
            key = "title-\(stageTitle)"
            landed = lineAge
        }
        if key != bassKey {
            bassLeaving = bassText
            bassLeftAt = pos
            bassKey = key
            bassText = text
            bassID += 1
        }
        // Without a heard beat, each word landing gives a small punch of its own.
        if !earOn && !sample { hit.punch = max(hit.punch, exp(-landed * 8) * 0.6) }
        frame.text = text.uppercased()
        frame.id = bassID
        frame.age = landed
        frame.leaving = bassLeaving.uppercased()
        frame.gone = Motion.smooth((pos - bassLeftAt) / 0.25)
        frame.kick = hit.kick
        frame.punch = hit.punch
        frame.tint = BassPainter.tint(theme.tones)
        s.bass = frame
        s.bassImage = bassPainter.picture(theme: theme, size: screenSize, punch: hit.punch, kick: hit.kick,
                                          flash: 0, time: s.time)
    }

    /// The song paints the cover in, and its lyrics, stroke by stroke.
    private func composePainting(_ s: inout Scene60, _ pos: Double, now: Date, step: Double, sample: Bool) {
        let aspect = screenSize.width / max(1, screenSize.height)
        if canvas == nil || abs((canvas?.aspect ?? 0) - aspect) > 0.01 { canvas = PaintCanvas(aspect: aspect) }
        let i = LRC.index(in: stageLines, at: pos)
        let line = i.map { stageLines[$0].text.isEmpty ? -1 : $0 } ?? -1
        let start = line >= 0 ? stageLines[line].time : -60
        let (list, times) = timedWords(line)
        let hit = punch(now, sample: sample, line: line, age: pos - (i.map { stageLines[$0].time } ?? 0))
        let songKey = sample ? "sample" : stageTitle + "|" + stageArtist
        s.paint = canvas?.paint(theme: theme, song: songKey + "|\(theme.id)", line: songKey + "|\(line)",
                                 text: list.joined(separator: " "), times: times, start: start, pos: pos,
                                 step: step, punch: hit.punch, speed: options.speed, time: s.time)
    }

    // MARK: Melt

    /// Turns listening on or off, and tries all of the Mac's sound if Music alone stays silent.
    private func followBeat(_ want: Bool) {
        if want != earOn {
            earOn = want
            earWide = false
            earSince = Date()
            display.beatNote = ""
            if want { ear.start(music: musicProcess()) } else { ear.stop() }
        } else if want, Date().timeIntervalSince(earSince) > 6 {
            let silent = ear.heard().loudest < 0.0005
            if silent && !earWide {
                log("ear: \(player.name) is silent, trying all sound")
                earWide = true
                earSince = Date()
                ear.start(music: nil)
            } else {
                let note = silent
                    ? "Can't hear the music yet. Check System Settings > Privacy & Security > Screen & System Audio Recording."
                    : "Hearing the beat."
                if display.beatNote != note { display.beatNote = note; log("ear: \(note)") }
            }
        }
    }

    private func musicProcess() -> pid_t? {
        player.app?.processIdentifier
    }

    private func meltLine(_ index: Int) -> MeltLine? {
        guard let liquid else { return nil }
        let w = Double(screenSize.width), h = Double(screenSize.height), big = h * 0.102 * options.textSize
        var words: [RowWord] = []
        if index == -2 {
            for n in 0..<3 {
                words.append(RowWord(text: "", index: n, x: w / 2 + Double(n - 1) * h * 0.049, y: h * 0.54,
                                     size: h * 0.102, time: 0))
            }
        } else {
            func place(_ share: Double) -> [RowWord] {
                Rows.place(lineText(index), lineLength: lineLength(index), given: lineWords(index), centerX: w / 2, centerY: h * 0.54,
                           maxWidth: w * 0.68 * share, maxHeight: h * 0.42, size: big, spacing: 1.15,
                           measure: MeltPainter.width)
            }
            func rowCount(_ list: [RowWord]) -> Int { Set(list.map { $0.y }).count }
            words = place(1)
            // Narrow the box while the number of rows stays the same, so no word is left alone.
            let count = rowCount(words)
            if count > 1 {
                for share in stride(from: 0.95, through: 0.4, by: -0.05) {
                    let tighter = place(share)
                    guard rowCount(tighter) == count, tighter.first?.size == words.first?.size else { break }
                    words = tighter
                }
            }
        }
        return liquid.line(index, words: words, screen: screenSize, scale: window != nil ? meltScale : 1)
    }

    /// Beats as (seconds ago, strength): the real ones, or a gentle push from each new line
    /// when the music can't be heard.
    private func beatsNow(_ now: Date, sample: Bool, line: Int, age: Double) -> [(age: Double, strength: Double)] {
        if sample {
            let t = now.timeIntervalSince(started).truncatingRemainder(dividingBy: 0.65)
            return [(age: t, strength: 0.8), (age: t + 0.65, strength: 0.8)]
        }
        let heard = ear.heard()
        if earOn && heard.loudest >= 0.0005 {
            return heard.beats.reversed().map { (age: now.timeIntervalSince($0.at), strength: $0.strength) }
        }
        return line >= 0 ? [(age: age, strength: 0.7)] : []
    }

    /// The cover under a thin layer of liquid. Words wait below the surface and rise as they are sung.
    private func composeMelt(_ s: inout Scene60, _ pos: Double, now: Date, step: Double, sample: Bool, fog: Bool = false) {
        guard let liquid else {
            s.style = .chaos
            composeChaos(&s, pos)
            return
        }
        if meltTheme != theme.id {
            if meltTheme >= 0 { meltUnder = meltLast; meltChanged = now }
            meltTheme = theme.id
            liquid.setPhoto(soft: theme.photoSoft, clear: theme.photoClear)
        }

        var current = -1, age = 60.0
        if let i = LRC.index(in: stageLines, at: pos) {
            current = stageLines[i].text.isEmpty ? -2 : i
            age = pos - stageLines[i].time
        }
        if meltNow?.index != current {
            meltBefore = meltNow
            meltNow = meltLine(current)
        }
        if current == -1 {
            s.caption = stageArtist
            s.captionY = 0.69
        }

        let power = s.calm ? 0 : options.beat
        let beats = beatsNow(now, sample: sample, line: current, age: age)
        var pulse = 0.0
        for beat in beats {
            let push: Double = Motion.smooth(beat.age / 0.08) * exp(-5.2 * beat.age)
            pulse = max(pulse, push * beat.strength * power)
        }
        let drift: Double = 0.20 * options.speed * (s.calm ? 0.2 : 1)
        meltFlow += step * (drift + 1.1 * pulse)

        let wide = Double(screenSize.width), high = Double(screenSize.height), unit = 1440 / max(1, wide)
        let melted = options.photoMelt * theme.meltShare
        let shine = 0.35 + 0.65 * min(1, melted * 2)
        let scale = window != nil ? meltScale : 1
        let width = Int(wide * scale), height = Int(high * scale)
        let clockTime = now.timeIntervalSince(started)

        var risen = [Float](repeating: 0, count: 44)
        var drops: [(x: Double, y: Double, age: Double)] = []
        for w in meltNow?.words ?? [] where w.index < 44 {
            if current == -2 {
                let wave: Double = max(0, sin(clockTime * 4 - Double(w.index) * 0.8))
                risen[w.index] = fog ? Float(wave * 0.4) : Float((0.35 + 0.6 * wave) * s.lyricsIn)
                continue
            }
            let t = age - w.time - 0.06
            // Fog wants how long ago each word was sung, to wipe it and grow its drops.
            risen[w.index] = fog ? Float(min(30, max(-1, t))) : Float(Motion.smooth(t / 0.34) * s.lyricsIn)
            if current >= 0, t > 0, t < 2.5 {
                drops.append((x: (w.x - wide / 2) * unit / 520, y: (w.y - high / 2) * unit / 520, age: t))
            }
        }
        drops.sort { $0.age < $1.age }

        func four(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> SIMD4<Float> {
            SIMD4<Float>(Float(a), Float(b), Float(c), Float(d))
        }
        // The order here must match Params in the shader.
        var values: [SIMD4<Float>] = []
        values.append(four(Double(width), Double(height), meltFlow, clockTime))
        if fog {
            values.append(four(pulse, Motion.smooth(age / 0.55), 1 - Motion.smooth(age / 1.2), s.lyricsIn))
        } else {
            values.append(four(pulse, melted, 0.35 + 0.65 * power, shine))
        }
        values.append(four(720, high * unit * 0.54, (meltNow?.halfWidth ?? 60) * unit, (meltNow?.halfHeight ?? 40) * unit))
        values.append(four(Motion.smooth(age / 0.4), Motion.smooth(age / 0.55), 0, 0))
        for n in 0..<3 {
            values.append(n < beats.count ? four(beats[n].age, beats[n].strength * power, 0, 0) : four(9, 0, 0, 0))
        }
        for n in 0..<4 {
            values.append(n < drops.count ? four(drops[n].x, drops[n].y, drops[n].age, 0) : four(0, 0, 9, 0))
        }
        for n in stride(from: 0, to: 44, by: 4) {
            values.append(SIMD4<Float>(risen[n], risen[n + 1], risen[n + 2], risen[n + 3]))
        }

        s.melt = liquid.draw(width: width, height: height, values: values, now: meltNow, before: meltBefore, fog: fog)
        meltLast = s.melt
        s.meltIn = Motion.smooth(now.timeIntervalSince(meltChanged) / 1.2)
        if s.meltIn >= 1 { meltUnder = nil }
        s.meltUnder = meltUnder
    }

    private func composeChaos(_ s: inout Scene60, _ pos: Double) {
        let leave = 0.5
        let i = LRC.index(in: stageLines, at: pos)
        let singing = i.map { !stageLines[$0].text.isEmpty } ?? false
        if let i, singing {
            let age = pos - stageLines[i].time
            s.lines.append(ShownLine(id: i, words: words(i), age: age, leaving: 0))
            if !s.calm { s.impact = Motion.impact(s.lines[0].words.map(\.word), age) * s.energy }
        } else {
            // Intro, instrumental gap or no lyrics: the song title.
            let age = pos - (i.map { stageLines[$0].time } ?? 0)
            s.lines.append(ShownLine(id: -1, words: words(-1), age: age, leaving: 0))
            s.caption = stageArtist
        }
        // The line before flies past while the new one arrives.
        if let i, pos - stageLines[i].time < leave {
            let gone = Motion.smooth((pos - stageLines[i].time) / leave)
            let before = lineBefore(i)
            if before != s.lines[0].id {
                let began = before >= 0 ? stageLines[before].time : -60
                s.lines.insert(ShownLine(id: before, words: words(before), age: pos - began, leaving: gone), at: 0)
            }
        }
    }

    /// The cover's own dots become each line, and gather back into the cover when nobody is singing.
    private func composeDust(_ s: inout Scene60, _ pos: Double) {
        let i = LRC.index(in: stageLines, at: pos)
        var current = -1, before = -1, age = 60.0, length = 60.0
        if let i {
            current = stageLines[i].text.isEmpty ? -1 : i
            before = lineBefore(i)
            age = pos - stageLines[i].time
            length = lineLength(i)
        }
        let to = dustShape(current), from = dustShape(before)
        // Short lines get a quicker flight, so the dots always land before the next one.
        let flight = Double(to.dots.map(\.delay).max() ?? 0) * 0.8 + 1.3
        let t = age / min(1, length / flight)
        let unit = Double(screenSize.height) / 900
        func shape(_ dots: [Dot], _ index: Int) -> DustPainter.Shape {
            index < 0
                ? DustPainter.Shape(dots: dots, dotSize: Float(4.9 * unit), whiten: 0)
                : DustPainter.Shape(dots: dots, dotSize: Float(2.9 * unit), whiten: 0.7)
        }
        painter.paint(width: Int(screenSize.width), height: Int(screenSize.height),
                      from: shape(from.dots, before), to: shape(to.dots, current), colors: theme.dots,
                      t: t, time: flow, energy: s.energy)
        s.dust = dustPicture()
        s.glyphs = to.glyphs.map { glyph in
            var g = glyph
            let arrived = Motion.smooth((t - glyph.time * 0.8 - 0.75) / 0.4)
            g.opacity = 0.7 * arrived * Motion.smooth((length - age) / 0.15)
            return g
        }
        if current < 0 {
            s.caption = stageArtist.isEmpty ? stageTitle : stageTitle + "  ·  " + stageArtist
            s.captionY = 0.765
        } else if let next = stageLines.indices.contains(current + 1) ? current + 1 : nil, age > 0.4,
                  !stageLines[next].text.isEmpty {
            _ = dustShape(next)            // ready ahead of time, so the change doesn't stutter
        }
    }

    private func dustPicture() -> CGImage? {
        guard painter.width > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(painter.pixels) as CFData) else { return nil }
        return CGImage(width: painter.width, height: painter.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: painter.width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Every word lights a star, and finished lines shrink away to build the song's own sky.
    private func composeSky(_ s: inout Scene60, _ pos: Double) {
        let i = LRC.index(in: stageLines, at: pos)
        let singing = i.map { !stageLines[$0].text.isEmpty } ?? false
        let current = singing ? (i ?? -1) : -1
        let age = i.map { pos - stageLines[$0].time } ?? pos
        let move = 1.1

        if let i {
            let before = lineBefore(i)
            for k in max(0, i - slots.count)..<max(i, 0) where !stageLines[k].text.isEmpty {
                if k == before && age < move { continue }
                s.finished.append(StarChain(points: row(k, sky: true).map { resting($0, k, 1) },
                                            lit: [], flash: [], tone: k))
            }
            if before >= 0 && age < move {
                addChain(&s, before, age: 60, shrink: Motion.smooth(age / move))
            }
        }
        if i != nil, current >= 0, lineBefore(current) < 0, age < 0.6 {
            addChain(&s, -1, age: 60, shrink: 0, fade: Motion.smooth(age / 0.6))
        }
        addChain(&s, current, age: age, shrink: 0)
        if current < 0 { s.caption = stageArtist }
    }

    /// A word's place on its way from the middle of the screen (0) to its spot in the sky (1).
    private func resting(_ w: RowWord, _ line: Int, _ shrink: Double) -> CGPoint {
        let wide = Double(screenSize.width), high = Double(screenSize.height)
        let zigzag = (w.index % 2 == 0 ? 1.0 : -1.0) * w.size * 0.2
        guard line >= 0, !slots.isEmpty else { return CGPoint(x: w.x, y: w.y + zigzag) }
        let slot = slots[line % slots.count]
        let smallX = slot.x + (w.x - wide / 2) * 0.13
        let smallY = slot.y + (w.y + zigzag - high * 0.53) * 0.22
        return CGPoint(x: w.x + (smallX - w.x) * shrink, y: w.y + zigzag + (smallY - w.y - zigzag) * shrink)
    }

    private func addChain(_ s: inout Scene60, _ line: Int, age: Double, shrink: Double, fade: Double = 0) {
        let scale = 1 - 0.85 * shrink
        var chain = StarChain(points: [], lit: [], flash: [], tone: max(0, line))
        for w in row(line, sky: true) {
            let t = age - w.time
            var p = resting(w, line, shrink)
            p.y += CGFloat(sin(flow * 0.8 + Double(w.index)) * 3 * s.energy * (1 - shrink))
            let lift = CGFloat(w.size * 0.66 * (1 - shrink))
            chain.points.append(CGPoint(x: p.x, y: p.y - lift))
            chain.lit.append(Motion.smooth(t / 0.3) * (1 - 0.2 * shrink) * (1 - fade))
            chain.flash.append(t > 0 ? exp(-4 * t) * s.energy * (1 - shrink) : 0)
            let seen = Motion.smooth((t - 0.1) / 0.3) * (1 - Motion.smooth(shrink * 1.6)) * (1 - fade)
            if seen > 0.01 {
                let font = Typeface.font(size: w.size, key: false, italic: false)
                s.skyWords.append(SkyWord(id: (line + 2) * 1000 + w.index, text: w.text, font: Font(font as CTFont),
                                          x: Double(p.x), y: Double(p.y), scale: scale, opacity: seen, tone: w.index))
            }
        }
        s.current.append(chain)
    }
}

// MARK: - Album art

struct Art {
    var blurred: CGImage
    var cover: CGImage
    var tones: [Tone]
    var dots: [UInt8]
    var photoSoft: [UInt8]
    var photoClear: [UInt8]
    var meltShare: Double
}

enum Artwork {
    /// Asks Music first. Streamed songs often give nothing, so Apple's public song search is the backup.
    static func find(_ song: Song, from player: Player, spotifyTrack: String) async -> Art? {
        if player == .music, let data = await fromMusic(song.title), let art = make(data) {
            log("artwork: from Music")
            return art
        }
        if player == .spotify, let data = await Player.spotifyCover(trackID: spotifyTrack), let art = make(data) {
            log("artwork: from Spotify's page")
            return art
        }
        if let data = await fromSearch(song), let art = make(data) {
            log("artwork: from iTunes search")
            return art
        }
        log("artwork: none found, using invented colours")
        return nil
    }

    private static func fromMusic(_ title: String) async -> Data? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: file) }
                let script = """
                on run argv
                  tell application "Music"
                    if name of current track is not (item 2 of argv) then error "different track"
                    set d to raw data of artwork 1 of current track
                  end tell
                  set f to open for access (POSIX file (item 1 of argv)) with write permission
                  write d to f
                  close access f
                end run
                """
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", script, file.path, title]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { done.resume(returning: nil); return }
                p.waitUntilExit()
                var data: Data?
                if p.terminationStatus == 0 { data = try? Data(contentsOf: file) }
                done.resume(returning: data)
            }
        }
    }

    private struct SearchReply: Decodable {
        struct Item: Decodable { var trackName: String?; var artworkUrl100: String? }
        var results: [Item]
    }

    private static func fromSearch(_ song: Song) async -> Data? {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [URLQueryItem(name: "term", value: song.cleanTitle + " " + song.mainArtist),
                        URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "limit", value: "5"),
                        URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US")]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = c.url, let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10)),
              let reply = try? JSONDecoder().decode(SearchReply.self, from: data) else { return nil }
        let wanted = song.cleanTitle.lowercased()
        let hit = reply.results.first { ($0.trackName ?? "").lowercased().hasPrefix(wanted) } ?? reply.results.first
        guard let link = hit?.artworkUrl100, let artURL = URL(string: link.replacingOccurrences(of: "100x100", with: "1000x1000")) else { return nil }
        return try? await URLSession.shared.data(for: URLRequest(url: artURL, timeoutInterval: 10)).0
    }

    private static func make(_ data: Data) -> Art? {
        guard let source = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return make(image: source)
    }

    /// Your picture, made ready for the styles. They all show a square cover filling the screen's width,
    /// so the picture goes into a square in the screen's own shape, with itself filling the rest.
    static func picture(_ source: CGImage, screen: CGSize) -> Art? {
        let n = 1600
        let r = min(1, max(0.3, Double(screen.height) / max(1, Double(screen.width))))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        g.interpolationQuality = .high
        let sw = Double(source.width), sh = Double(source.height)
        func fill(_ rect: CGRect) {
            let k = max(Double(rect.width) / sw, Double(rect.height) / sh)
            let w = sw * k, h = sh * k
            g.draw(source, in: CGRect(x: Double(rect.midX) - w / 2, y: Double(rect.midY) - h / 2, width: w, height: h))
        }
        fill(CGRect(x: 0, y: 0, width: n, height: n))
        let band = CGRect(x: 0, y: Double(n) * (1 - r) / 2, width: Double(n), height: Double(n) * r)
        g.clip(to: band)
        fill(band)
        guard let framed = g.makeImage() else { return nil }
        return make(image: framed)
    }

    private static func make(image source: CGImage) -> Art? {
        guard let small = shrink(source, to: 64), let medium = shrink(source, to: 600),
              let dots = shrink(source, to: DustPainter.side),
              let blurred = soften(small.image, 6), let cover = soften(medium.image, 2.5) else { return nil }
        let bytes = small.bytes
        let pixels = stride(from: 0, to: bytes.count, by: 4).map { i -> Tone in
            Tone.from(r: Double(bytes[i]) / 255, g: Double(bytes[i + 1]) / 255, b: Double(bytes[i + 2]) / 255)
        }
        // Melt uses its own two copies of the cover.
        guard let softSmall = shrink(source, to: 128), let softImage = soften(softSmall.image, 6.5),
              let clearBig = shrink(source, to: 768), let clearImage = soften(clearBig.image, 2.1),
              let soft = shrink(softImage, to: 128), let clear = shrink(clearImage, to: 768) else { return nil }
        let share = PhotoMood.melt(pixels, side: 64, hasFace: hasFace(medium.image))
        log(String(format: "artwork: photo melt share %.2f", share))
        return Art(blurred: blurred, cover: cover, tones: Tone.palette(pixels), dots: dots.bytes,
                   photoSoft: soft.bytes, photoClear: clear.bytes, meltShare: share)
    }

    private static func shrink(_ source: CGImage, to n: Int) -> (image: CGImage, bytes: [UInt8])? {
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let image: CGImage? = bytes.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let g = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                    bytesPerRow: n * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            g.interpolationQuality = .high
            // Fill the square without stretching covers that are not square.
            let scale = CGFloat(n) / CGFloat(min(source.width, source.height))
            let w = CGFloat(source.width) * scale, h = CGFloat(source.height) * scale
            g.draw(source, in: CGRect(x: (CGFloat(n) - w) / 2, y: (CGFloat(n) - h) / 2, width: w, height: h))
            return g.makeImage()
        }
        guard let image else { return nil }
        return (image, bytes)
    }

    private static func hasFace(_ image: CGImage) -> Bool {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return !(request.results ?? []).isEmpty
    }

    private static func soften(_ image: CGImage, _ amount: Double) -> CGImage? {
        let input = CIImage(cgImage: image)
        let soft = input.clampedToExtent().applyingGaussianBlur(sigma: amount).cropped(to: input.extent)
        return CIContext().createCGImage(soft, from: input.extent)
    }
}

// MARK: - Lyrics lookup

enum Lyrics {
    enum Kind: String { case timed, plain, none }

    /// Timed lyrics if anyone has made them; otherwise the plain words, paced through the song.
    static func find(_ song: Song) async -> ([LyricLine], Kind) {
        var params = [("track_name", song.title), ("artist_name", song.artist)]
        if !song.album.isEmpty { params.append(("album_name", song.album)) }
        if song.duration >= 1 { params.append(("duration", String(Int(song.duration.rounded())))) }
        var plain: String?
        if let data = await get(LyricsURL.make("get", params)),
           let record = try? JSONDecoder().decode(LyricsRecord.self, from: data) {
            if let text = record.syncedLyrics, !text.isEmpty { return (LRC.parse(text), .timed) }
            plain = record.plainLyrics
        }
        let search = LyricsURL.make("search", [("track_name", song.cleanTitle), ("artist_name", song.mainArtist)])
        if let data = await get(search),
           let records = try? JSONDecoder().decode([LyricsRecord].self, from: data) {
            if let text = LyricsRecord.best(records, duration: song.duration)?.syncedLyrics {
                return (LRC.parse(text), .timed)
            }
            if plain == nil || plain?.isEmpty == true { plain = LyricsRecord.bestPlain(records, duration: song.duration)?.plainLyrics }
        }
        if let plain, !plain.isEmpty {
            let paced = PlainLyrics.pace(plain, duration: song.duration)
            if !paced.isEmpty { return (paced, .plain) }
        }
        return ([], .none)
    }

    private static func get(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Musea/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (github.com/KshitijDhariwal/musea)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            log("lyrics \(url.lastPathComponent): HTTP \(code)")
            return code == 200 ? data : nil
        } catch {
            log("lyrics \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }
}

@main
struct MuseaApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
