// Bass.swift: the style for heavy rap. Big words land one or two at a time,
// and every kick pushes the cover out like a speaker cone.
import AppKit
import CoreImage
import CoreText
import SwiftUI

/// What Bass shows in one frame.
struct BassFrame {
    var text = ""              // the word, or two short words, being sung
    var id = 0                 // changes when new words land
    var age = 9.0              // seconds since they landed
    var leaving = ""           // the words before, drifting away
    var gone = 1.0             // 0 to 1 while they drift
    var kick = 9.0             // seconds since the last kick
    var punch = 0.0            // the kick's strength, falling away quickly
    var tint = Color.orange
}

/// Draws the cover as a hard two-colour print that bulges out on every kick.
final class BassPainter {
    private let context = CIContext(options: [.cacheIntermediates: false, .priorityRequestLow: false])
    private var themeID = -1
    private var base: CIImage?
    private var dark = CIColor(red: 0.04, green: 0.03, blue: 0.03)
    private var bright = CIColor(red: 0.9, green: 0.45, blue: 0.2)

    func picture(theme: Theme, size: CGSize, punch: Double, kick: Double, flash: Double, time: Double) -> CGImage? {
        guard let cover = theme.cover else { return nil }
        let w = max(320, size.width / 2), h = max(200, size.height / 2)
        if theme.id != themeID || base == nil {
            themeID = theme.id
            let img = CIImage(cgImage: cover)
            let scale = max(w / img.extent.width, h / img.extent.height) * 1.08
            let scaled = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let dx = (scaled.extent.width - w) / 2, dy = (scaled.extent.height - h) / 2
            base = scaled.transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
            let (d, b) = BassPainter.colours(theme.tones)
            dark = d
            bright = b
        }
        guard let base else { return nil }
        let centre = CIVector(x: w / 2, y: h / 2)
        // The cone: a bulge from the middle, plus a ring that runs outward after the kick.
        var img = base.clampedToExtent()
        img = img.applyingFilter("CIBumpDistortion", parameters: [
            kCIInputCenterKey: centre, kCIInputRadiusKey: w * 0.55, kCIInputScaleKey: 0.38 * punch])
        let ring = kick < 0.6 ? (0.08 + kick * 1.6) * w : 0
        if ring > 0 {
            img = img.applyingFilter("CIBumpDistortion", parameters: [
                kCIInputCenterKey: centre, kCIInputRadiusKey: ring, kCIInputScaleKey: -0.10 * (1 - kick / 0.6)])
        }
        // A gentle drift so it never sits still.
        let z = 1 + 0.012 * sin(time * 0.2)
        img = img.transformed(by: CGAffineTransform(translationX: -w / 2, y: -h / 2)
            .concatenating(CGAffineTransform(scaleX: z, y: z))
            .concatenating(CGAffineTransform(translationX: w / 2, y: h / 2)))
        img = img.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.35, kCIInputSaturationKey: 0])
        img = img.applyingFilter("CIFalseColor", parameters: ["inputColor0": dark, "inputColor1": bright])
        img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.35 + 0.55 * punch + 0.25 * flash])
        img = img.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: 1.1, kCIInputRadiusKey: 1.6])
        return context.createCGImage(img.cropped(to: CGRect(x: 0, y: 0, width: w, height: h)),
                                     from: CGRect(x: 0, y: 0, width: w, height: h))
    }

    /// The cover's most vivid colour for the light, and its deepest for the shadow.
    static func colours(_ tones: [Tone]) -> (CIColor, CIColor) {
        let vivid = tones.max { a, b in a.s * (1 - abs(a.b - 0.7)) < b.s * (1 - abs(b.b - 0.7)) } ?? Tone(h: 0.06, s: 0.8, b: 0.9)
        let deep = tones.min { $0.b < $1.b } ?? Tone(h: 0, s: 0, b: 0.1)
        func ci(_ t: Tone, _ s: Double, _ b: Double) -> CIColor {
            let c = NSColor(hue: t.h, saturation: s, brightness: b, alpha: 1).usingColorSpace(.sRGB) ?? .orange
            return CIColor(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent)
        }
        return (ci(deep, min(0.7, deep.s), 0.07), ci(vivid, max(0.55, min(0.95, vivid.s)), 0.95))
    }

    static func tint(_ tones: [Tone]) -> Color {
        let (_, b) = colours(tones)
        return Color(red: Double(b.red) * 0.5 + 0.5, green: Double(b.green) * 0.5 + 0.5, blue: Double(b.blue) * 0.5 + 0.5)
    }
}

/// The outline of some text, so it can be filled or stroked. Centred on the origin.
struct TextShape: Shape {
    let path: CGPath

    func path(in rect: CGRect) -> Path {
        Path(path).offsetBy(dx: rect.midX, dy: rect.midY)
    }

    private static var cache: [String: CGPath] = [:]

    static func make(_ text: String, _ font: NSFont) -> CGPath {
        let key = "\(text)|\(font.fontName)|\(Int(font.pointSize))"
        if let hit = cache[key] { return hit }
        if cache.count > 64 { cache.removeAll() }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let out = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var points = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &points)
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            for i in 0..<count {
                if let g = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) {
                    out.addPath(g, transform: CGAffineTransform(translationX: points[i].x, y: points[i].y))
                }
            }
        }
        // Centre it, and turn it the right way up for SwiftUI.
        let box = out.boundingBoxOfPath
        var flip = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: -box.midX, y: -box.midY)
        let done = out.copy(using: &flip) ?? out
        cache[key] = done
        return done
    }

    /// Impact when the font is left to the style; otherwise the chosen one, as heavy as it goes.
    static func bassFont(_ size: Double) -> NSFont {
        if Typeface.choice == .auto, let impact = NSFont(name: "Impact", size: size) { return impact }
        return Typeface.make(size: size, weight: .black, italic: false, own: .default)
    }
}

struct BassView: View {
    var frame: BassFrame
    var width: CGFloat
    var height: CGFloat

    var body: some View {
        ZStack {
            if !frame.leaving.isEmpty && frame.gone < 1 {
                shape(frame.leaving)
                    .fill(.white)
                    .scaleEffect(1 - frame.gone * 0.25)
                    .offset(y: -frame.gone * height * 0.1)
                    .opacity((1 - frame.gone) * 0.7)
            }
            if !frame.text.isEmpty {
                let s = shape(frame.text)
                // Sound-wave echoes ring out on each kick.
                ForEach(0..<2, id: \.self) { e in
                    let kt = frame.kick - Double(e) * 0.07
                    if kt >= 0 && kt < 0.5 {
                        s.stroke(e == 0 ? Color.white : frame.tint, lineWidth: 3 / (1 + kt * 0.9))
                            .scaleEffect(1 + kt * 0.9)
                            .opacity(min(1, max(0, (0.5 - kt) * 1.6)) * 0.55)
                    }
                }
                let spring = 1 + 0.32 * exp(-frame.age * 10) * cos(frame.age * 24)
                let split = 2 + frame.punch * 10
                ZStack {
                    s.fill(Color(red: 1, green: 0.24, blue: 0.32).opacity(0.7)).offset(x: -split).blendMode(.plusLighter)
                    s.fill(Color(red: 0.24, green: 0.75, blue: 1).opacity(0.7)).offset(x: split).blendMode(.plusLighter)
                    s.fill(.white).shadow(color: .black.opacity(0.35), radius: 24)
                }
                .compositingGroup()
                .scaleEffect(spring * (1 + frame.punch * 0.06))
                .opacity(min(1, frame.age / 0.06))
                .id(frame.id)
            }
        }
        .frame(width: width, height: height)
        .position(x: width / 2, y: height * 0.53)
    }

    private func shape(_ text: String) -> TextShape {
        var size = Double(height) * 0.32
        var font = TextShape.bassFont(size)
        let wide = NSAttributedString(string: text, attributes: [.font: font]).size().width
        if wide > width * 0.84 {
            size *= Double(width * 0.84 / wide)
            font = TextShape.bassFont(size)
        }
        return TextShape(path: TextShape.make(text, font))
    }
}
