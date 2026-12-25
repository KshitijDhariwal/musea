// Picture.swift: Your picture, a photo you choose, kept still behind the lyrics.
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum OwnPicture {
    /// Muséa keeps its own copy, so moving or deleting the original doesn't matter.
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Musea/picture")
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Opens a file picker and keeps a copy of the chosen picture.
    @MainActor @discardableResult static func choose(_ options: Options, useAsStyle: Bool = true) -> Bool {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a picture for your lock screen"
        panel.prompt = "Use Picture"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let source = panel.url else { return false }
        guard let data = try? Data(contentsOf: source),
              let probe = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(probe) > 0 else {
            log("your picture: could not read \(source.lastPathComponent)")
            return false
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            log("your picture: could not save: \(error)")
            return false
        }
        thumb = nil
        options.pictureStamp = Date().timeIntervalSince1970
        if useAsStyle { options.style = .picture }
        log("your picture: chose \(source.lastPathComponent)")
        return true
    }

    /// The picture, turned the right way up and no bigger than needed.
    static func image(maxPixel: Int) -> CGImage? {
        guard exists, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @MainActor private static var thumb: (stamp: Double, image: CGImage?)?

    /// A small copy for the Styles page.
    @MainActor static func thumbnail() -> CGImage? {
        let stamp = UserDefaults.standard.double(forKey: "pictureStamp")
        if let thumb, thumb.stamp == stamp { return thumb.image }
        let made = image(maxPixel: 420)
        thumb = (stamp, made)
        return made
    }
}

/// Your picture filling the screen, dimmed a little, and a touch more where the lyrics sit.
struct PictureBackdrop: View {
    var picture: CGImage?
    var theme: Theme
    var dim: Double
    var time: Double

    var body: some View {
        GeometryReader { geo in
            let w: CGFloat = geo.size.width
            let h: CGFloat = geo.size.height
            ZStack {
                if let picture {
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: w, height: h)
                        .clipped()
                } else {
                    // No picture chosen yet: the song's colours, until one is.
                    ThemeWash(theme: theme, time: time, impact: 0, darken: 0.1)
                }
                Color.black.opacity(dim)
                RadialGradient(colors: [.black.opacity(0.1 + dim * 0.6), .clear],
                               center: UnitPoint(x: 0.5, y: 0.49), startRadius: 0, endRadius: w * 0.48)
                    .scaleEffect(x: 1, y: 0.62)
                LinearGradient(colors: [.black.opacity(0.25), .clear, .clear, .black.opacity(0.3)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: w, height: h)
        }
    }
}
