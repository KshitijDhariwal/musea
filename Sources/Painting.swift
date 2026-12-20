// Painting.swift: the song paints the cover in, stroke by stroke. The lyrics are painted too.
import AppKit
import CoreText

/// One word of the line being painted, where it sits on the canvas and when it is sung.
private struct PaintWord {
    var box: CGRect
    var at: Double
}

final class PaintCanvas {
    private let width = 1280, height: Int
    private let ctx: CGContext
    private let maskW: Int, maskH: Int
    private var mask: [UInt8]
    private var words: [PaintWord] = []
    private var lineKey = ""
    private var songKey = ""
    private var colours: [UInt8] = []          // the cover, 160 by 160, RGBA
    private var themeID = -1
    private var parts: [(x: Double, y: Double, life: Int)] = []
    private var rng = SystemRandomNumberGenerator()
    private var frame = 0
    private var last: CGImage?

    init(aspect: Double) {
        height = Int((1280 / max(0.5, aspect)).rounded())
        ctx = CGContext(data: nil, width: 1280, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setLineCap(.round)
        maskW = 1280 / 4
        maskH = height / 4
        mask = [UInt8](repeating: 0, count: maskW * maskH)
        clear()
    }

    var aspect: Double { Double(width) / Double(height) }

    private func clear() {
        ctx.setFillColor(CGColor(srgbRed: 0.937, green: 0.914, blue: 0.875, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        parts = (0..<900).map { _ in fresh() }
    }

    private func fresh() -> (x: Double, y: Double, life: Int) {
        (Double.random(in: 0..<Double(width), using: &rng), Double.random(in: 0..<Double(height), using: &rng),
         Int.random(in: 20...80, using: &rng))
    }

    private func useTheme(_ theme: Theme) {
        guard theme.id != themeID, let cover = theme.cover else { return }
        themeID = theme.id
        var px = [UInt8](repeating: 0, count: 160 * 160 * 4)
        if let c = CGContext(data: &px, width: 160, height: 160, bitsPerComponent: 8, bytesPerRow: 640,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            c.interpolationQuality = .medium
            c.draw(cover, in: CGRect(x: 0, y: 0, width: 160, height: 160))
        }
        colours = px
    }

    /// The cover's colour under a point. Canvas points have y going up, like the cover bitmap's rows reversed.
    private func colour(_ x: Double, _ y: Double) -> (Double, Double, Double) {
        guard !colours.isEmpty else { return (0.5, 0.5, 0.5) }
        let u = min(1, max(0, (x - Double(width) / 2) / Double(width) + 0.5))
        let v = min(1, max(0, (y / Double(height) - 0.5) * Double(height) / Double(width) + 0.5))
        let i = (Int((1 - v) * 159) * 160 + Int(u * 159)) * 4
        return (Double(colours[i]) / 255, Double(colours[i + 1]) / 255, Double(colours[i + 2]) / 255)
    }

    private func flow(_ x: Double, _ y: Double, _ t: Double) -> Double {
        sin(x * 0.0036 + t * 0.07) * 1.4 + cos(y * 0.0046 - t * 0.05) * 1.6 + sin((x + y) * 0.0015) * 1.1
    }

    /// Lays out the line in big bold letters, as a mask: 255 inside a letter, 100 in its painted outline.
    private func setLine(_ text: String, times: [Double], start: Double) {
        words = []
        mask = [UInt8](repeating: 0, count: maskW * maskH)
        let list = text.split(separator: " ").map(String.init)
        guard !list.isEmpty, let c = CGContext(data: &mask, width: maskW, height: maskH, bitsPerComponent: 8,
                                               bytesPerRow: maskW, space: CGColorSpaceCreateDeviceGray(),
                                               bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        let half = (list.count + 1) / 2
        let rows = list.count > 3 ? [Array(list[0..<half]), Array(list[half...])] : [list]
        var size = Double(maskH) * 0.2
        func font() -> NSFont { Typeface.make(size: size, weight: .heavy, italic: false, own: .default) }
        func measure(_ s: String) -> Double { NSAttributedString(string: s, attributes: [.font: font()]).size().width }
        let widest = rows.map { measure($0.joined(separator: " ")) }.max() ?? 1
        if widest > Double(maskW) * 0.84 { size *= Double(maskW) * 0.84 / widest }
        let space = measure(" ")
        var index = 0
        for pass in 0..<2 {
            index = 0
            for (r, row) in rows.enumerated() {
                let total = row.map(measure).reduce(0, +) + space * Double(row.count - 1)
                var x = (Double(maskW) - total) / 2
                let y = Double(maskH) * 0.56 - Double(r) * size * 1.1 + (rows.count == 2 ? size * 0.55 : 0)
                for w in row {
                    let wide = measure(w)
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: w, attributes: [
                        .font: font(), .foregroundColor: NSColor.white,
                        .strokeWidth: pass == 0 ? -1.0 : 0.0, .strokeColor: NSColor.white]))
                    c.textPosition = CGPoint(x: x, y: y - size * 0.32)
                    if pass == 0 {
                        // The outline: the word drawn thick in a darker grey.
                        c.setTextDrawingMode(.fillStroke)
                        c.setLineWidth(size * 0.16)
                        c.setLineJoin(.round)
                        c.setStrokeColor(gray: 100 / 255, alpha: 1)
                        c.setFillColor(gray: 100 / 255, alpha: 1)
                        let line2 = CTLineCreateWithAttributedString(NSAttributedString(string: w, attributes: [
                            .font: font(), .foregroundColor: NSColor(white: 100 / 255, alpha: 1)]))
                        CTLineDraw(line2, c)
                        let at = start + (index < times.count ? times[index] : 0)
                        words.append(PaintWord(box: CGRect(x: (x - 3) * 4, y: (y - size * 0.75) * 4,
                                                           width: (wide + 6) * 4, height: size * 1.5 * 4), at: at))
                    } else {
                        c.setTextDrawingMode(.fill)
                        CTLineDraw(line, c)
                    }
                    x += wide + space
                    index += 1
                }
            }
        }
    }

    private func sung(_ x: Double, _ y: Double, _ pos: Double) -> Bool {
        for w in words where w.box.contains(CGPoint(x: x, y: y)) { return w.at <= pos }
        return false
    }

    private func maskAt(_ x: Double, _ y: Double) -> UInt8 {
        let mx = Int(x / 4), my = maskH - 1 - Int(y / 4)
        guard mx >= 0, mx < maskW, my >= 0, my < maskH else { return 0 }
        return mask[my * maskW + mx]
    }

    /// Paints a little more. `line` identifies the line, so a new one is laid out once.
    func paint(theme: Theme, song: String, line: String, text: String, times: [Double], start: Double,
               pos: Double, step: Double, punch: Double, speed: Double, time: Double) -> CGImage? {
        useTheme(theme)
        if song != songKey { songKey = song; clear() }
        if line != lineKey { lineKey = line; setLine(text, times: times, start: start) }
        let dt = min(step, 0.05)

        // The cover, in strokes that follow a slow flow.
        let n = Int(Double(150 + 650 * punch) * dt * 40 * max(0.3, speed))
        for _ in 0..<n {
            let k = Int.random(in: 0..<parts.count, using: &rng)
            var p = parts[k]
            let a = flow(p.x, p.y, time) + Double.random(in: -0.2...0.2, using: &rng)
            let len = Double.random(in: 10...36, using: &rng)
            let nx = p.x + cos(a) * len, ny = p.y + sin(a) * len
            if !(maskAt(p.x, p.y) > 40 && sung(p.x, p.y, pos)) {
                let c = colour(p.x, p.y)
                let j = { Double.random(in: -0.045...0.045, using: &self.rng) }
                ctx.setStrokeColor(CGColor(srgbRed: c.0 + j(), green: c.1 + j(), blue: c.2 + j(), alpha: 0.55))
                ctx.setLineWidth(Double.random(in: 2...9, using: &rng))
                ctx.move(to: CGPoint(x: p.x, y: p.y))
                ctx.addLine(to: CGPoint(x: nx, y: ny))
                ctx.strokePath()
            }
            p = (nx, ny, p.life - 1)
            if p.life < 0 || nx < 0 || ny < 0 || nx > Double(width) || ny > Double(height) { p = fresh() }
            parts[k] = p
        }

        // The sung words: a dark painted outline, then dense pale strokes inside.
        if !words.isEmpty {
            let lo = words.map(\.box.minY).min() ?? 0, hi = words.map(\.box.maxY).max() ?? 0
            for _ in 0..<Int(1400 * dt * 20) {
                let x = Double.random(in: 0..<Double(width), using: &rng)
                let y = Double.random(in: lo..<max(lo + 1, hi), using: &rng)
                let m = maskAt(x, y)
                guard m > 40, sung(x, y, pos) else { continue }
                let a = Double.random(in: -0.25...0.25, using: &rng)
                let inside = m > 200
                let len = inside ? Double.random(in: 7...13, using: &rng) : Double.random(in: 9...17, using: &rng)
                if inside {
                    ctx.setStrokeColor(CGColor(srgbRed: 0.98, green: 0.965, blue: 0.94, alpha: 0.92))
                    ctx.setLineWidth(Double.random(in: 2.5...5.5, using: &rng))
                } else {
                    let c = colour(x, y)
                    ctx.setStrokeColor(CGColor(srgbRed: c.0 * 0.22, green: c.1 * 0.22, blue: c.2 * 0.22, alpha: 0.75))
                    ctx.setLineWidth(Double.random(in: 3...7, using: &rng))
                }
                ctx.move(to: CGPoint(x: x - cos(a) * len / 2, y: y - sin(a) * len / 2))
                ctx.addLine(to: CGPoint(x: x + cos(a) * len / 2, y: y + sin(a) * len / 2))
                ctx.strokePath()
            }
        }

        // Making the picture costs a copy, so every other frame is enough.
        frame += 1
        if frame % 2 == 0 || last == nil { last = ctx.makeImage() }
        return last
    }
}
