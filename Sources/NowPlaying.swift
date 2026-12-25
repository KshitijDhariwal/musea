// NowPlaying.swift: the rich menu, the moving menu bar icon and the floating lyrics.
import AppKit
import SwiftUI

/// What is playing right now, for the menu and the floating lyrics.
@MainActor
final class NowPlaying: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var source = ""
    @Published var line = ""
    @Published var lineID = -1
    @Published var playing = false
    @Published var hasLyrics = false
    @Published var elapsed = 0.0
    @Published var length = 0.0
    @Published var cover: CGImage?
    @Published var tint = Color.gray
    @Published var status = ""
    /// Set by the app: sends play, skip and seek to whichever player is followed.
    var control: (Player.Action) -> Void = { _ in }

    static func time(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Menu header

struct MenuHeader: View {
    @ObservedObject var now: NowPlaying

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                cover
                VStack(alignment: .leading, spacing: 2) {
                    Text(now.title.isEmpty ? "Nothing playing" : now.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(now.title.isEmpty ? "Play a song in Apple Music or Spotify" : now.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !now.source.isEmpty {
                        Text(now.playing ? now.source : now.source + " · Paused")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 0)
            }
            if !now.title.isEmpty {
                progress
                Text(now.line.isEmpty ? (now.hasLyrics ? "♪" : now.status) : now.line)
                    .font(Typeface.swiftUI(size: 14, weight: .medium, italic: false))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(now.lineID)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.3), value: now.lineID)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(width: 300, alignment: .leading)
    }

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(now.tint.opacity(0.35))
            if let art = now.cover {
                Image(decorative: art, scale: 1).resizable().interpolation(.high)
            } else {
                Image(systemName: "music.note").foregroundStyle(.secondary)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
    }

    private var progress: some View {
        let share = now.length > 0 ? min(1, max(0, now.elapsed / now.length)) : 0
        return VStack(spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(now.tint).frame(width: geo.size.width * share)
                }
            }
            .frame(height: 4)
            HStack {
                Text(NowPlaying.time(now.elapsed))
                Spacer()
                Text(now.length > 0 ? "-" + NowPlaying.time(now.length - now.elapsed) : "")
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Menu bar icon

enum MenuIcon {
    /// A ring with liquid inside. `phase` moves the wave, `swell` lifts it on a beat.
    static func image(phase: Double, swell: Double, moving: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { box in
            NSColor.black.set()
            let ring = NSBezierPath(ovalIn: box.insetBy(dx: 1.6, dy: 1.6))
            ring.lineWidth = 1.5
            ring.stroke()
            NSBezierPath(ovalIn: box.insetBy(dx: 3.4, dy: 3.4)).addClip()
            let height = 1.3 + (moving ? 0.5 + 1.6 * swell : 0)
            let level = 8.2 + 1.2 * swell
            let wave = NSBezierPath()
            wave.move(to: NSPoint(x: 0, y: 0))
            for i in 0...36 {
                let x = Double(i) * 0.5
                wave.line(to: NSPoint(x: x, y: level + height * sin(x * 0.8 + phase)))
            }
            wave.line(to: NSPoint(x: 18, y: 0))
            wave.close()
            wave.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Muséa"
        return image
    }
}

// MARK: - Controls shared by floating lyrics and the lock screen

/// Previous, play or pause, next.
struct TransportButtons: View {
    @ObservedObject var now: NowPlaying
    var size: CGFloat = 13

    var body: some View {
        HStack(spacing: size * 1.1) {
            button("backward.fill", size) { now.control(.previous) }
            button(now.playing ? "pause.fill" : "play.fill", size * 1.25) { now.control(.playPause) }
            button("forward.fill", size) { now.control(.next) }
        }
    }

    private func button(_ icon: String, _ s: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: s, weight: .semibold))
                .frame(width: s * 1.9, height: s * 1.9)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(.white)
    }
}

/// Shrinks a little while held, so a press is felt.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The song's timeline. Drag anywhere along it to jump; the jump happens on letting go.
struct Timeline: View {
    @ObservedObject var now: NowPlaying
    var showsTimes = true
    @State private var dragging: Double?

    var body: some View {
        let length = max(1, now.length)
        let shown = dragging ?? min(1, max(0, now.elapsed / length))
        HStack(spacing: 8) {
            if showsTimes { time(dragging.map { $0 * length } ?? now.elapsed) }
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(0.9)).frame(width: max(4, w * shown))
                }
                .frame(height: dragging == nil ? 4 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in dragging = min(1, max(0, g.location.x / max(1, w))) }
                    .onEnded { g in
                        let to = min(1, max(0, g.location.x / max(1, w))) * length
                        dragging = nil
                        if now.length > 0 { now.control(.seek(to)) }
                    })
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 16)
            if showsTimes { time(length) }
        }
    }

    private func time(_ t: Double) -> some View {
        Text(NowPlaying.time(t))
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
            .frame(minWidth: 30)
    }
}

/// A hosting view that answers the first click even when Muséa isn't the active app,
/// and says when the pointer comes and goes.
final class ClickHost<V: View>: NSHostingView<V> {
    private var watcher: HoverWatcher?

    var onHover: ((Bool) -> Void)? {
        didSet {
            if let watcher { watcher.report = onHover ?? { _ in }; return }
            guard let onHover else { return }
            let w = HoverWatcher(report: onHover)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: w, userInfo: nil))
            watcher = w
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Receives the pointer coming and going for a tracking area.
final class HoverWatcher: NSResponder {
    var report: (Bool) -> Void

    init(report: @escaping (Bool) -> Void) {
        self.report = report
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { report(true) }
    override func mouseExited(with event: NSEvent) { report(false) }
}

// MARK: - Floating lyrics

/// The floating window's own state: hovering, and moving or resizing it by hand.
@MainActor
final class FloatState: ObservableObject {
    @Published var hovering = false
    weak var panel: NSPanel?
    var hide: () -> Void = {}
    private var moveStart: (mouse: NSPoint, frame: NSRect)?

    static let minSize = NSSize(width: 420, height: 84)
    static let maxSize = NSSize(width: 1400, height: 420)
    static let startSize = NSSize(width: 480, height: 84)

    func move() {
        guard let panel else { return }
        let m = NSEvent.mouseLocation
        if moveStart == nil { moveStart = (m, panel.frame) }
        guard let s = moveStart else { return }
        panel.setFrameOrigin(NSPoint(x: s.frame.minX + m.x - s.mouse.x, y: s.frame.minY + m.y - s.mouse.y))
    }

    /// From the bottom-right corner: wider to the right, taller downwards, the top stays put.
    func resize() {
        guard let panel else { return }
        let m = NSEvent.mouseLocation
        if moveStart == nil { moveStart = (m, panel.frame) }
        guard let s = moveStart else { return }
        let w = min(FloatState.maxSize.width, max(FloatState.minSize.width, s.frame.width + m.x - s.mouse.x))
        let h = min(FloatState.maxSize.height, max(FloatState.minSize.height, s.frame.height - (m.y - s.mouse.y)))
        panel.setFrame(NSRect(x: s.frame.minX, y: s.frame.maxY - h, width: w, height: h), display: true)
    }

    func finish() {
        moveStart = nil
        save()
    }

    func resetSize() {
        guard let panel else { return }
        let f = panel.frame
        panel.setFrame(NSRect(x: f.minX, y: f.maxY - FloatState.startSize.height,
                              width: FloatState.startSize.width, height: FloatState.startSize.height), display: true, animate: true)
        save()
    }

    func save() {
        guard let panel else { return }
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: "floatingFrame")
    }
}

struct FloatingView: View {
    @ObservedObject var now: NowPlaying
    @ObservedObject var state: FloatState

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height, w = geo.size.width
            let art = min(h - 20, 150, w * 0.3)
            let big = min(46, max(15, h * 0.25))
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: art * 0.2).fill(now.tint.opacity(0.4))
                    if let cover = now.cover { Image(decorative: cover, scale: 1).resizable().interpolation(.high) }
                }
                .frame(width: art, height: art)
                .clipShape(RoundedRectangle(cornerRadius: art * 0.2))
                VStack(alignment: .leading, spacing: max(2, h * 0.04)) {
                    Text(now.line.isEmpty ? "♪" : now.line)
                        .font(Typeface.swiftUI(size: big, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(h > 150 ? 4 : h > 100 ? 3 : 2)
                        .minimumScaleFactor(0.6)
                        .id(now.lineID)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)),
                                                removal: .opacity.combined(with: .offset(y: -8))))
                    ZStack(alignment: .leading) {
                        Text(now.title + (now.artist.isEmpty ? "" : " · " + now.artist))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .opacity(state.hovering ? 0 : 1)
                        HStack(spacing: 10) {
                            TransportButtons(now: now, size: 11)
                            Timeline(now: now, showsTimes: w > 420)
                        }
                        .opacity(state.hovering ? 1 : 0)
                        .allowsHitTesting(state.hovering)
                    }
                    .frame(height: 22)
                }
                .animation(.easeInOut(duration: 0.35), value: now.lineID)
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .frame(width: w, height: h)
        }
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 20).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 20).fill(now.tint.opacity(0.22))
                RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(state.hovering ? 0.28 : 0.14), lineWidth: 0.5)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 20))
        // Drag anywhere on the window to move it.
        .gesture(DragGesture(minimumDistance: 2).onChanged { _ in state.move() }.onEnded { _ in state.finish() })
        .overlay(alignment: .topTrailing) {
            Button(action: state.hide) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(.black.opacity(0.45)))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .foregroundStyle(.white.opacity(0.85))
            .padding(7)
            .opacity(state.hovering ? 1 : 0)
            .allowsHitTesting(state.hovering)
            .help("Hide floating lyrics")
        }
        .overlay(alignment: .bottomTrailing) {
            // The corner grip: drag to make the window bigger or smaller.
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1).onChanged { _ in state.resize() }.onEnded { _ in state.finish() })
                .opacity(state.hovering ? 1 : 0)
                .allowsHitTesting(state.hovering)
                .padding(2)
        }
        .animation(.easeOut(duration: 0.2), value: state.hovering)
        .environment(\.colorScheme, .dark)
        .contextMenu {
            Button("Reset Size", action: state.resetSize)
            Button("Hide Floating Lyrics", action: state.hide)
        }
    }
}

/// Lets the floating window go anywhere, even over the menu bar or partly off screen.
final class FreePanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// A small window of lyrics that floats above other windows while you work.
@MainActor
final class FloatingLyrics {
    private var panel: NSPanel?
    private var shown = false
    private var watchers: [NSObjectProtocol] = []
    private let state = FloatState()

    func update(want: Bool, now: NowPlaying, hide: @escaping () -> Void) {
        state.hide = hide
        if want && panel == nil { make(now) }
        guard let panel, want != shown else { return }
        shown = want
        if want {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.35
            panel.animator().alphaValue = want ? 1 : 0
        }, completionHandler: { [weak self] in
            DispatchQueue.main.async {
                if self?.shown == false { self?.panel?.orderOut(nil); self?.state.hovering = false }
            }
        })
    }

    private func make(_ now: NowPlaying) {
        let size = FloatState.startSize
        let p = FreePanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isMovableByWindowBackground = false
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.minSize = FloatState.minSize
        p.maxSize = FloatState.maxSize
        p.contentMinSize = FloatState.minSize
        p.contentMaxSize = FloatState.maxSize
        let host = ClickHost(rootView: FloatingView(now: now, state: state))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        host.onHover = { [weak self] inside in self?.state.hovering = inside }
        p.contentView = host
        state.panel = p

        let saved = UserDefaults.standard.string(forKey: "floatingFrame").map(NSRectFromString)
        let oldOrigin = UserDefaults.standard.string(forKey: "floatingOrigin").map(NSPointFromString)
        func onScreen(_ r: NSRect) -> Bool { NSScreen.screens.contains { $0.frame.intersects(r.insetBy(dx: 30, dy: 15)) } }
        if var saved, onScreen(saved) {
            let w = min(FloatState.maxSize.width, max(FloatState.minSize.width, saved.width))
            let h = min(FloatState.maxSize.height, max(FloatState.minSize.height, saved.height))
            saved = NSRect(x: saved.minX, y: saved.maxY - h, width: w, height: h)
            p.setFrame(saved, display: false)
        } else if let oldOrigin, onScreen(NSRect(origin: oldOrigin, size: size)) {
            p.setFrameOrigin(oldOrigin)
        } else if let screen = NSScreen.main {
            p.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 28))
        }
        // Edge resizing by macOS itself, as well as the corner grip.
        for name in [NSWindow.didEndLiveResizeNotification, NSWindow.didMoveNotification] {
            watchers.append(NotificationCenter.default.addObserver(forName: name, object: p, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.state.save() }
            })
        }
        panel = p
    }
}

// MARK: - Music controls on the lock screen

struct LockControlsView: View {
    @ObservedObject var now: NowPlaying

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(now.tint.opacity(0.4))
                if let cover = now.cover { Image(decorative: cover, scale: 1).resizable().interpolation(.high) }
            }
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(now.title.isEmpty ? "Nothing playing" : now.title)
                        .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(now.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Timeline(now: now)
                TransportButtons(now: now, size: 15).frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(width: 380)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(now.tint.opacity(0.18))
                RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Music controls that appear on the lock screen when you move the mouse or touch a key.
@MainActor
final class LockControls {
    private var window: NSWindow?
    private var shown = 0.0

    func show(now: NowPlaying, screen: NSScreen, lift: (Int) -> Void) {
        close()
        let host = ClickHost(rootView: LockControlsView(now: now))
        let size = host.fittingSize
        // Bottom left, away from the clock and the password field.
        let frame = NSRect(x: screen.frame.minX + 36, y: screen.frame.minY + 36, width: size.width, height: size.height)
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.ignoresMouseEvents = false
        w.canBecomeVisibleWithoutLogin = true
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.level = NSWindow.Level(rawValue: Int(Int32.max) - 1)
        host.onHover = { inside in if inside { log("lock controls: pointer arrived") } }
        w.contentView = host
        w.setFrame(frame, display: true)
        w.alphaValue = 0
        w.orderFrontRegardless()
        lift(w.windowNumber)
        window = w
        shown = 0
        log("lock controls: ready")
    }

    /// 0 hides them, 1 shows them fully. Smoothed so they fade.
    func update(_ target: Double) {
        guard let window else { return }
        shown += (target - shown) * (target > shown ? 0.2 : 0.06)
        if abs(target - shown) < 0.004 { shown = target }
        let a = CGFloat(shown)
        if window.alphaValue != a { window.alphaValue = a }
        // Hidden controls must not catch clicks meant for the lock screen.
        window.ignoresMouseEvents = shown < 0.3
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }
}
