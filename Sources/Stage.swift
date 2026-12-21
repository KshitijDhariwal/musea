// Stage.swift: the app window. The live preview fills it, and controls float on glass.
import SwiftUI

private enum Panel: String, CaseIterable {
    case adjust, timing

    var icon: String {
        switch self {
        case .adjust: return "slider.horizontal.3"
        case .timing: return "clock.arrow.circlepath"
        }
    }

    var name: String {
        switch self {
        case .adjust: return "Adjust"
        case .timing: return "Lyrics timing"
        }
    }
}

private struct Glass: ViewModifier {
    var radius: CGFloat
    var tint: Color

    func body(content: Content) -> some View {
        content.background {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(tint.opacity(0.12))
                RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        }
    }
}

private extension View {
    func glass(_ radius: CGFloat, _ tint: Color) -> some View { modifier(Glass(radius: radius, tint: tint)) }
}

/// A capsule button that turns white when chosen.
private struct Chip: View {
    var title: String?
    var icon: String?
    var chosen: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 13, weight: .medium)) }
                if let title { Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1) }
            }
            .padding(.horizontal, title == nil ? 9 : 12)
            .frame(height: 30)
            .foregroundStyle(chosen ? Color.black : Color.white.opacity(0.92))
            .background(Capsule().fill(chosen ? Color.white : Color.white.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.18), value: chosen)
    }
}

struct StageView: View {
    @ObservedObject var options: Options
    @ObservedObject var display: Display
    @ObservedObject var now: NowPlaying
    var tryFullScreen: () -> Void
    var openStyles: () -> Void

    @State private var panel: Panel?
    @State private var lastMove = Date()
    @State private var controls = true
    @State private var hovering = false

    private var tint: Color { now.tint }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                preview(geo.size)
                VStack(spacing: 0) {
                    HStack(alignment: .top) {
                        nowCard
                        Spacer()
                        HStack(spacing: 6) {
                            Chip(title: options.enabled ? "Pause Muséa" : "Resume Muséa",
                                 icon: options.enabled ? "pause.fill" : "play.fill", chosen: !options.enabled) { options.enabled.toggle() }
                            Chip(title: "Preview", icon: "arrow.up.left.and.arrow.down.right", chosen: false, action: tryFullScreen)
                                .help("Preview full screen for 20 seconds")
                        }
                        .padding(6)
                        .glass(22, tint)
                    }
                    .padding(.top, 16)
                    .padding(.horizontal, 16)
                    Spacer()
                    if let panel {
                        panelView(panel)
                            .frame(width: 330)
                            .glass(20, tint)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                            .padding(.bottom, 10)
                    }
                    dock.padding(.bottom, 18)
                }
                .opacity(controls ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: controls)
                .animation(.spring(response: 0.32, dampingFraction: 0.86), value: panel)
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 640, minHeight: 400)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                lastMove = Date()
                if !controls { controls = true }
            case .ended:
                hovering = false
                lastMove = .distantPast
            }
        }
        .task {
            // Controls step aside after a few quiet seconds, unless a panel is open.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                let idle = Date().timeIntervalSince(lastMove) > 3
                let want = panel != nil || !idle
                if controls != want { controls = want }
            }
        }
    }

    // MARK: Preview

    private func preview(_ size: CGSize) -> some View {
        let screen = display.screen
        let scale = min(size.width / max(1, screen.width), size.height / max(1, screen.height))
        return ZStack {
            if display.windowPreview {
                LyricsView(display: display)
                    .frame(width: screen.width, height: screen.height)
                    .scaleEffect(scale)
                    .frame(width: screen.width * scale, height: screen.height * scale)
            } else {
                Text("Showing on the lock screen")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { panel = nil }
    }

    // MARK: Now playing

    private var nowCard: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(tint.opacity(0.5))
                if let art = now.cover, !display.sample {
                    Image(decorative: art, scale: 1).resizable().interpolation(.high)
                } else {
                    Image(systemName: "music.note").font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 1) {
                Text(display.sample ? "Sample lyrics" : now.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(display.sample ? "Play a song in Apple Music or Spotify" : now.artist + " · " + now.source)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
        }
        .padding(.vertical, 7)
        .padding(.leading, 7)
        .padding(.trailing, 14)
        .frame(maxWidth: 320, alignment: .leading)
        .glass(14, tint)
    }

    // MARK: Dock

    private var dock: some View {
        HStack(spacing: 6) {
            ForEach(StylesPage.main) { style in
                Chip(title: style.name, icon: style.icon, chosen: options.style == style) { options.style = style }
            }
            if !StylesPage.main.contains(options.style) {
                Chip(title: options.style.name, icon: options.style.icon, chosen: true) {}
            }
            Chip(title: "More", icon: "square.grid.2x2", chosen: false, action: openStyles)
                .help("All styles")
            Rectangle().fill(.white.opacity(0.2)).frame(width: 0.5, height: 20).padding(.horizontal, 4)
            ForEach(Panel.allCases, id: \.self) { p in
                Chip(title: nil, icon: p.icon, chosen: panel == p) { panel = panel == p ? nil : p }
                    .help(p.name)
            }
        }
        .padding(6)
        .glass(22, tint)
    }

    // MARK: Panels

    @ViewBuilder
    private func panelView(_ p: Panel) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(p.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
            switch p {
            case .adjust: StyleSettings(options: options, display: display).tint(.white)
            case .timing: timing
            }
        }
        .padding(18)
        .foregroundStyle(.white)
    }

    private var timing: some View {
        VStack(alignment: .leading, spacing: 12) {
            if display.sample {
                Text("Play a song to nudge its lyrics.")
                    .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.7))
            } else {
                Text("If \(now.title) runs early or late, nudge it. Muséa remembers it for this song.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Chip(title: "Earlier", icon: "backward", chosen: false) { options.shiftLyrics(0.25) }
                    Text(options.nudgeText)
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .frame(maxWidth: .infinity)
                    Chip(title: "Later", icon: "forward", chosen: false) { options.shiftLyrics(-0.25) }
                }
                if options.nudge != 0 {
                    HStack {
                        Spacer()
                        Button("Reset for this song") { options.shiftLyrics(-options.nudge) }
                            .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
        }
    }

}
