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

// MARK: - Floating lyrics

struct FloatingView: View {
    @ObservedObject var now: NowPlaying
    var hide: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(now.tint.opacity(0.4))
                if let art = now.cover { Image(decorative: art, scale: 1).resizable().interpolation(.high) }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(now.line.isEmpty ? "♪" : now.line)
                    .font(Typeface.swiftUI(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .id(now.lineID)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)),
                                            removal: .opacity.combined(with: .offset(y: -8))))
                Text(now.title + (now.artist.isEmpty ? "" : " · " + now.artist))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            .animation(.easeInOut(duration: 0.35), value: now.lineID)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 480, height: 72)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 20).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 20).fill(now.tint.opacity(0.22))
                RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
            }
        }
        .environment(\.colorScheme, .dark)
        .contextMenu {
            Button("Hide Floating Lyrics", action: hide)
        }
    }
}

/// A small window of lyrics that floats above other windows while you work.
@MainActor
final class FloatingLyrics {
    private var panel: NSPanel?
    private var shown = false
    private var moved: NSObjectProtocol?

    func update(want: Bool, now: NowPlaying, hide: @escaping () -> Void) {
        if want && panel == nil { make(now, hide) }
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
                if self?.shown == false { self?.panel?.orderOut(nil) }
            }
        })
    }

    private func make(_ now: NowPlaying, _ hide: @escaping () -> Void) {
        let size = NSSize(width: 480, height: 72)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: FloatingView(now: now, hide: hide))
        host.frame = NSRect(origin: .zero, size: size)
        p.contentView = host
        let saved = UserDefaults.standard.string(forKey: "floatingOrigin").map(NSPointFromString)
        if let saved, NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: saved.x + 40, y: saved.y + 20)) }) {
            p.setFrameOrigin(saved)
        } else if let screen = NSScreen.main {
            p.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 28))
        }
        moved = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { _ in
            UserDefaults.standard.set(NSStringFromPoint(p.frame.origin), forKey: "floatingOrigin")
        }
        panel = p
    }
}
