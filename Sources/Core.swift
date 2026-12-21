// Core.swift: plain logic with no UI. Lyrics parsing, song matching and timing.
import Foundation

struct Song: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: Double   // seconds, 0 if unknown

    static func == (a: Song, b: Song) -> Bool {
        a.title == b.title && a.artist == b.artist
    }

    /// Drops extras such as (From "Movie"), [Live] and " - Remastered" for a wider search.
    var cleanTitle: String {
        var s = title
        for pattern in [#"\s*[\(\[][^\)\]]*[\)\]]"#, #"\s+-\s+.*$"#, #"\s+(feat|ft)\.?\s+.*$"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? title : s
    }

    var mainArtist: String {
        let first = artist.components(separatedBy: CharacterSet(charactersIn: ",&;")).first ?? artist
        let t = first.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? artist : t
    }
}

struct LyricLine: Equatable {
    var time: Double
    var text: String       // empty means an instrumental gap
    var words: [Double] = []   // when each word starts, if the lyrics are timed word by word
}

enum LRC {
    private static let lineStamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
    private static let wordStamp = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)>"#)

    static func parse(_ raw: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let ns = rawLine as NSString
            let hits = lineStamp.matches(in: rawLine, range: NSRange(location: 0, length: ns.length))
            guard let last = hits.last else { continue }
            let rest = ns.substring(from: last.range.location + last.range.length)
            let (text, times) = words(in: rest)
            for h in hits {
                out.append(LyricLine(time: seconds(ns, h), text: text, words: times))
            }
        }
        return out.sorted { $0.time < $1.time }
    }

    private static func seconds(_ ns: NSString, _ h: NSTextCheckingResult) -> Double {
        let m = Double(ns.substring(with: h.range(at: 1))) ?? 0
        let s = Double(ns.substring(with: h.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
        return m * 60 + s
    }

    /// The plain text of a line, and a start time for each word when the line carries them.
    static func words(in rest: String) -> (text: String, times: [Double]) {
        func split(_ s: String) -> [String] {
            s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        }
        let ns = rest as NSString
        let hits = wordStamp.matches(in: rest, range: NSRange(location: 0, length: ns.length))
        guard let first = hits.first else { return (split(rest).joined(separator: " "), []) }
        var words = split(ns.substring(to: first.range.location))
        var times = [Double](repeating: seconds(ns, first), count: words.count)
        for (k, h) in hits.enumerated() {
            let start = h.range.location + h.range.length
            let end = k + 1 < hits.count ? hits[k + 1].range.location : ns.length
            let t = seconds(ns, h)
            for (j, w) in split(ns.substring(with: NSRange(location: start, length: end - start))).enumerated() {
                words.append(w)
                times.append(t + Double(j) * 0.15)
            }
        }
        return (words.joined(separator: " "), times)
    }

    /// Index of the line being sung at `pos`, or nil before the first line.
    static func index(in lines: [LyricLine], at pos: Double) -> Int? {
        lines.lastIndex { $0.time <= pos }
    }
}

struct LyricsRecord: Decodable {
    var duration: Double?
    var syncedLyrics: String?
    var plainLyrics: String?

    /// Picks the untimed result closest in length, for songs nobody has timed yet.
    static func bestPlain(_ all: [LyricsRecord], duration: Double) -> LyricsRecord? {
        let plain = all.filter { !($0.plainLyrics ?? "").isEmpty }
        guard duration > 0 else { return plain.first }
        func gap(_ r: LyricsRecord) -> Double { abs((r.duration ?? 0) - duration) }
        return plain.filter { gap($0) <= 15 }.min { gap($0) < gap($1) }
    }

    /// Picks the timed result closest in length, so the timing fits this recording.
    static func best(_ all: [LyricsRecord], duration: Double) -> LyricsRecord? {
        let synced = all.filter { !($0.syncedLyrics ?? "").isEmpty }
        guard duration > 0 else { return synced.first }
        func gap(_ r: LyricsRecord) -> Double { abs((r.duration ?? 0) - duration) }
        return synced.filter { gap($0) <= 8 }.min { gap($0) < gap($1) }
    }
}

/// Untimed lyrics, spread gently through the song: longer lines get longer, and a blank line is a short pause.
enum PlainLyrics {
    static func pace(_ text: String, duration: Double) -> [LyricLine] {
        let rows = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let words = rows.filter { !$0.isEmpty }
        guard !words.isEmpty, duration > 20 else { return [] }
        let start = min(12, duration * 0.07), end = duration * 0.93
        let weight = { (r: String) -> Double in r.isEmpty ? 4 : Double(max(8, r.count)) }
        let total = rows.map(weight).reduce(0, +)
        var out: [LyricLine] = [], at = start
        var lastBlank = true
        for r in rows {
            if r.isEmpty && lastBlank { continue }
            out.append(LyricLine(time: at, text: r))
            at += (end - start) * weight(r) / total
            lastBlank = r.isEmpty
        }
        out.append(LyricLine(time: end, text: ""))
        return out
    }
}

enum LyricsURL {
    static func make(_ endpoint: String, _ params: [(String, String)]) -> URL {
        var c = URLComponents(string: "https://lrclib.net/api/" + endpoint)!
        c.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }
}

/// Keeps the song position moving between readings from Music.
struct PlayClock {
    var base: Double = 0
    var at = Date()
    var playing = false

    func position(_ now: Date) -> Double {
        playing ? base + max(0, now.timeIntervalSince(at)) : base
    }
}

/// What the small script that asks Music for its state sends back.
struct MusicReading: Decodable {
    var state: String
    var pos: Double?
    var t: Double?         // milliseconds since 1970, when pos was read
    var name: String?
    var artist: String?
    var album: String?
    var duration: Double?
}

// MARK: - Style: repeatable randomness (a line always looks the same, even after a seek)

struct Dice {
    private var state: UInt64
    init(_ text: String) {
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        state = h
    }
    mutating func next() -> Double {   // 0..<1
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return Double((z ^ (z >> 31)) >> 11) / 9007199254740992.0
    }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
}

// MARK: - Style: colours from the album art

struct Tone: Equatable {
    var h: Double, s: Double, b: Double

    static func from(r: Double, g: Double, b: Double) -> Tone {
        let hi = max(r, g, b), lo = min(r, g, b), d = hi - lo
        guard hi > 0, d > 0 else { return Tone(h: 0, s: 0, b: hi) }
        var h: Double
        if hi == r { h = (g - b) / d } else if hi == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h /= 6
        if h < 0 { h += 1 }
        return Tone(h: h, s: d / hi, b: hi)
    }

    /// The three strongest colours. Black-and-white art gives neutral tones.
    static func palette(_ pixels: [Tone]) -> [Tone] {
        let bins = 12
        var weight = [Double](repeating: 0, count: bins)
        var best = [Tone?](repeating: nil, count: bins)
        for p in pixels where p.s > 0.18 && p.b > 0.15 {
            let i = min(bins - 1, Int(p.h * Double(bins)))
            let w = p.s * p.b
            weight[i] += w
            if best[i] == nil || w > best[i]!.s * best[i]!.b { best[i] = p }
        }
        guard weight.reduce(0, +) > Double(pixels.count) * 0.02 else {
            return [Tone(h: 0, s: 0, b: 0.75), Tone(h: 0, s: 0, b: 0.5), Tone(h: 0, s: 0, b: 0.3)]
        }
        var out = (0..<bins).sorted { weight[$0] > weight[$1] }.prefix(3).compactMap { weight[$0] > 0 ? best[$0] : nil }
        while out.count < 3 {
            var t = out[out.count - 1]
            t.h = (t.h + 0.06).truncatingRemainder(dividingBy: 1)
            out.append(t)
        }
        return out
    }

    /// Used when no album art can be found.
    static func invented(for title: String) -> [Tone] {
        var d = Dice(title)
        let h = d.next()
        return [0, 0.08, 0.55].map { Tone(h: (h + $0).truncatingRemainder(dividingBy: 1), s: 0.6, b: 0.8) }
    }
}

// MARK: - Style: scattering a line across the screen

struct PlacedWord: Equatable {
    var text: String
    var x: Double, y: Double       // centre, inside the lyrics area
    var width: Double, height: Double
    var size: Double               // font size
    var key: Bool, italic: Bool, slam: Bool
    var tilt: Double
    var time: Double               // seconds after the line starts
    var fromX: Double, fromY: Double
}

enum Composer {
    static func words(_ text: String) -> [String] {
        text.split(separator: " ").flatMap { token -> [String] in
            // Japanese, Chinese and similar text has no spaces, so cut it into short pieces.
            let chars = Array(token)
            let isCJK = token.unicodeScalars.contains { (0x3040...0x9FFF).contains($0.value) }
            guard isCJK, chars.count > 5 else { return [String(token)] }
            return stride(from: 0, to: chars.count, by: 4).map { String(chars[$0..<min($0 + 4, chars.count)]) }
        }
    }

    /// When each word arrives, in seconds after the line starts. Uses the song's own word times
    /// when it has them. Otherwise words are spread by syllables, and slow lines unfold slowly.
    static func times(_ words: [String], lineLength: Double, given: [Double] = []) -> [Double] {
        if !given.isEmpty, given.count == words.count {
            return given.map { min(max(0, $0), max(0, lineLength - 0.1)) }
        }
        let weights = words.map(syllables)
        let total = max(1, weights.reduce(0, +))
        // About 0.55 s a syllable, stretched part of the way when the singer holds a slow line.
        let natural = total * 0.55
        let span = min(lineLength * 0.72, natural + max(0, lineLength - natural) * 0.35)
        var sum = 0.0
        var out: [Double] = []
        for w in weights { out.append(span * sum / total); sum += w }
        return out
    }

    /// A rough syllable count, enough to pace a line.
    static func syllables(_ word: String) -> Double {
        let lower = word.lowercased()
        let latin = lower.unicodeScalars.contains { $0.isASCII && CharacterSet.letters.contains($0) }
        guard latin else { return Double(max(1, word.count)) }
        var count = 0, inVowel = false
        for ch in lower {
            let vowel = "aeiouy".contains(ch)
            if vowel && !inVowel { count += 1 }
            inVowel = vowel
        }
        if lower.hasSuffix("e") && !lower.hasSuffix("le") && count > 1 { count -= 1 }
        return Double(max(1, count))
    }

    /// `measure` gives a word's size at 100 points. Words keep reading order and never overlap.
    static func place(_ text: String, lineLength: Double, given: [Double] = [], width W: Double, height H: Double,
                      measure: (_ word: String, _ key: Bool, _ italic: Bool) -> (Double, Double)) -> [PlacedWord] {
        let list = words(text)
        guard !list.isEmpty else { return [] }
        var dice = Dice(text)
        let longest = list.map(\.count).max() ?? 0
        var keyUsed = 0
        var items: [(text: String, mult: Double, key: Bool, italic: Bool, w: Double, h: Double)] = []
        for word in list {
            let isKey = word.count == longest && keyUsed < 1 + list.count / 8
            if isKey { keyUsed += 1 }
            let mult = isKey ? dice.range(1.6, 2.0) : word.count <= 3 ? dice.range(0.55, 0.8) : dice.range(0.8, 1.3)
            let italic = !isKey && dice.next() < 0.4
            let m = measure(word, isKey, italic)
            items.append((word, mult, isKey, italic, m.0 / 100 * 1.04, m.1 / 100))
        }
        let limits = (0..<list.count).map { _ in dice.range(0.55, 0.95) * W }

        // Shrink until every row fits.
        var base = H * 0.3
        var rows: [[Int]] = []
        func rowWidth(_ row: [Int]) -> Double {
            row.reduce(0) { $0 + items[$1].w * items[$1].mult * base } + Double(row.count - 1) * base * 0.3
        }
        func rowHeight(_ row: [Int]) -> Double { row.map { items[$0].h * items[$0].mult * base }.max() ?? 0 }
        for _ in 0..<80 {
            rows = [[]]
            for i in items.indices {
                let candidate = rows[rows.count - 1] + [i]
                if candidate.count > 1 && rowWidth(candidate) > limits[rows.count - 1] {
                    rows.append([i])
                } else {
                    rows[rows.count - 1] = candidate
                }
            }
            let total = rows.reduce(0) { $0 + rowHeight($1) }
            if total <= H && rows.allSatisfy({ rowWidth($0) <= W }) { break }
            base *= 0.95
        }

        let when = times(list, lineLength: lineLength, given: given)
        let total = rows.reduce(0) { $0 + rowHeight($1) }
        let gap = min(max(0, H - total) / Double(rows.count + 1), base * 0.45)
        var top = max(0, H - total - gap * Double(rows.count - 1)) * dice.range(0.3, 0.7)
        var left = dice.next() < 0.5
        var out: [PlacedWord] = []
        for row in rows {
            let height = rowHeight(row)
            var x = max(0, W - rowWidth(row)) * (left ? dice.range(0.02, 0.35) : dice.range(0.65, 0.98))
            left.toggle()
            for i in row {
                let it = items[i]
                let size = it.mult * base, w = it.w * size, h = it.h * size
                let angle = dice.range(0, 2 * Double.pi)
                out.append(PlacedWord(
                    text: it.text, x: x + w / 2, y: top + height / 2 + (height - h) / 2 * dice.range(-0.7, 0.7),
                    width: w, height: h, size: size, key: it.key, italic: it.italic,
                    slam: it.key || dice.next() < 0.2,
                    tilt: dice.range(-1, 1) * (w > W * 0.3 ? 1.2 : 4),
                    time: when[i], fromX: cos(angle) * 110, fromY: sin(angle) * 70))
                x += w + base * 0.3
            }
            top += height + gap
        }
        return out
    }
}

// MARK: - Style: motion

struct WordPose: Equatable {
    var scale = 1.0, x = 0.0, y = 0.0, opacity = 1.0, blur = 0.0
}

enum Motion {
    static func smooth(_ t: Double) -> Double {
        let c = min(1, max(0, t)); return c * c * (3 - 2 * c)
    }

    static func pose(_ w: PlacedWord, _ t: Double, calm: Bool, energy: Double = 1) -> WordPose {
        guard t > 0 else { return WordPose(opacity: 0) }
        var p = WordPose()
        if w.slam && !calm {
            let hit = 0.2
            if t < hit {                                   // rush toward the screen, speeding up
                let left = 1 - pow(t / hit, 2)
                p.scale = 1 + 2.4 * left * energy
                p.blur = 12 * left
                p.opacity = smooth(t / 0.14)
            } else {                                       // land with a small recoil
                p.scale = 1 - 0.07 * exp(-9 * (t - hit)) * cos(16 * (t - hit))
            }
        } else {                                           // glide in and come to rest
            let left = exp(-5.5 * t)
            p.x = w.fromX * left * energy
            p.y = w.fromY * left * energy
            p.blur = 9 * left
            p.opacity = smooth(t / 0.35)
        }
        // Slow float once settled.
        let settled = smooth((t - 0.6) / 1.5)
        p.x += sin(t * 0.8 + w.x * 0.01) * 5 * settled
        p.y += cos(t * 0.65 + w.y * 0.013) * 4 * settled
        return p
    }

    /// How strongly the latest slam is still being felt, 1 fading to 0.
    static func impact(_ words: [PlacedWord], _ t: Double) -> Double {
        words.filter { $0.slam && $0.key && t >= $0.time + 0.2 }.map { exp(-6 * (t - $0.time - 0.2)) }.max() ?? 0
    }
}

// MARK: - Style: a line set in plain centred rows

struct RowWord: Equatable {
    var text: String
    var index: Int
    var x: Double, y: Double       // centre, in screen points
    var size: Double               // font size
    var time: Double               // seconds after the line starts
}

enum Rows {
    /// `measure` gives a word's width at 100 points. The text shrinks until it fits the box.
    static func place(_ text: String, lineLength: Double, given: [Double] = [], centerX: Double, centerY: Double,
                      maxWidth: Double, maxHeight: Double, size wanted: Double, spacing: Double,
                      measure: (String) -> Double) -> [RowWord] {
        let list = Composer.words(text)
        guard !list.isEmpty else { return [] }
        let widths = list.map { measure($0) / 100 }
        let when = Composer.times(list, lineLength: lineLength, given: given)
        var size = wanted * (text.count < 12 ? 1.6 : 1)
        var rows: [[Int]] = []
        func width(_ row: [Int]) -> Double {
            row.reduce(0) { $0 + widths[$1] * size } + Double(row.count - 1) * size * 0.3
        }
        for _ in 0..<80 {
            rows = [[]]
            for i in list.indices {
                let candidate = rows[rows.count - 1] + [i]
                if candidate.count > 1 && width(candidate) > maxWidth {
                    rows.append([i])
                } else {
                    rows[rows.count - 1] = candidate
                }
            }
            let tall = Double(rows.count) * size * spacing
            if tall <= maxHeight && rows.allSatisfy({ width($0) <= maxWidth }) { break }
            size *= 0.95
        }
        var out: [RowWord] = []
        for (r, row) in rows.enumerated() {
            var x = centerX - width(row) / 2
            let y = centerY + (Double(r) - Double(rows.count - 1) / 2) * size * spacing
            for i in row {
                let w = widths[i] * size
                out.append(RowWord(text: list[i], index: i, x: x + w / 2, y: y, size: size, time: when[i]))
                x += w + size * 0.3
            }
        }
        return out
    }
}

// MARK: - Style: Stardust

struct Dot {
    var x: Float, y: Float
    var delay: Float               // seconds after the line starts
}

/// Moves the dots of the album cover between shapes and paints them into a picture.
final class DustPainter {
    static let side = 80                       // the cover is side x side dots
    static let count = side * side

    private(set) var width = 0, height = 0
    private(set) var pixels: [UInt8] = []      // premultiplied RGBA
    private let a: [Float], b: [Float], c: [Float]

    init() {
        var d = Dice("stardust")
        a = (0..<DustPainter.count).map { _ in Float(d.next()) }
        b = (0..<DustPainter.count).map { _ in Float(d.next()) }
        c = (0..<DustPainter.count).map { _ in Float(d.next()) }
    }

    /// The dots arranged as the album cover.
    func cover(centerX: Double, centerY: Double, size: Double) -> [Dot] {
        let n = DustPainter.side, step = size / Double(n)
        return (0..<DustPainter.count).map { i in
            Dot(x: Float(centerX + (Double(i % n) - Double(n - 1) / 2) * step),
                y: Float(centerY + (Double(i / n) - Double(n - 1) / 2) * step),
                delay: a[i] * 0.5)
        }
    }

    /// Spreads all the dots evenly over the inside of some letters.
    func spread(over points: [Dot], seed: String) -> [Dot] {
        guard !points.isEmpty else { return [] }
        var d = Dice(seed)
        return (0..<DustPainter.count).map { _ in points[min(points.count - 1, Int(d.next() * Double(points.count)))] }
    }

    struct Shape {
        var dots: [Dot]
        var dotSize: Float
        var whiten: Float          // 0 keeps the cover's colours, 1 is white
    }

    /// `t` is seconds since the move from one shape to the other began.
    func paint(width w: Int, height h: Int, from: Shape, to: Shape, colors: [UInt8],
               t: Double, time: Double, energy: Double) {
        if w != width || h != height {
            width = w; height = h
            pixels = [UInt8](repeating: 0, count: w * h * 4)
        }
        let n = DustPainter.count
        guard from.dots.count == n, to.dots.count == n, colors.count >= n * 4, w > 0, h > 0 else { return }
        let now = Float(t), clock = Float(time), power = Float(energy)
        pixels.withUnsafeMutableBufferPointer { out in
            out.update(repeating: 0)
            for i in 0..<n {
                let p = from.dots[i], q = to.dots[i]
                let ja = a[i], jb = b[i], jc = c[i]
                let raw = min(1, max(0, (now - q.delay * 0.8 - ja * 0.25) / 0.85))
                let e = raw * raw * (3 - 2 * raw)
                let arc = sinf(e * Float.pi) * power
                let turn = jb * 6.283 + e * 4
                let x = p.x + (q.x - p.x) * e + cosf(turn) * arc * (60 + 170 * jc) + sinf(clock * 1.3 + ja * 9) * 1.1 * power
                let y = p.y + (q.y - p.y) * e + sinf(turn) * arc * (50 + 120 * jc) + cosf(clock * 1.1 + jb * 9) * 1.1 * power
                let size = from.dotSize + (to.dotSize - from.dotSize) * e
                let white = from.whiten + (to.whiten - from.whiten) * e
                let k = i * 4
                let red = Float(colors[k]) + (255 - Float(colors[k])) * white
                let green = Float(colors[k + 1]) + (255 - Float(colors[k + 1])) * white
                let blue = Float(colors[k + 2]) + (255 - Float(colors[k + 2])) * white

                // A small square with soft edges, so slow movement stays smooth.
                let left = x - size / 2, right = x + size / 2, top = y - size / 2, bottom = y + size / 2
                guard right > 0, bottom > 0, left < Float(w), top < Float(h) else { continue }
                let x0 = max(0, Int(left)), x1 = min(w - 1, Int(right))
                let y0 = max(0, Int(top)), y1 = min(h - 1, Int(bottom))
                guard x0 <= x1, y0 <= y1 else { continue }
                for py in y0...y1 {
                    let coverY = min(bottom, Float(py + 1)) - max(top, Float(py))
                    for px in x0...x1 {
                        let coverX = min(right, Float(px + 1)) - max(left, Float(px))
                        let amount = max(0, coverX * coverY)
                        let keep = 1 - amount
                        let o = (py * w + px) * 4
                        out[o] = UInt8(min(255, red * amount + Float(out[o]) * keep))
                        out[o + 1] = UInt8(min(255, green * amount + Float(out[o + 1]) * keep))
                        out[o + 2] = UInt8(min(255, blue * amount + Float(out[o + 2]) * keep))
                        out[o + 3] = UInt8(min(255, 255 * amount + Float(out[o + 3]) * keep))
                    }
                }
            }
        }
    }
}

// MARK: - Style: Song constellation

enum Sky {
    static let columns = 10, rowCount = 6

    /// Where each finished line rests in the sky. Every song fills it in its own order.
    static func slots(for title: String, width: Double, height: Double) -> [(x: Double, y: Double)] {
        var d = Dice("sky " + title)
        var cells: [(x: Double, y: Double)] = []
        for r in 0..<rowCount {
            for c in 0..<columns {
                cells.append((x: width * (Double(c) + 0.5 + d.range(-0.22, 0.22)) / Double(columns),
                              y: height * (0.24 + 0.58 * (Double(r) + 0.5 + d.range(-0.2, 0.2)) / Double(rowCount))))
            }
        }
        for i in stride(from: cells.count - 1, to: 0, by: -1) {
            cells.swapAt(i, min(i, Int(d.next() * Double(i + 1))))
        }
        return cells
    }
}

// MARK: - Sample lyrics for the app window, used while no music is playing

enum Sample {
    static let length = 20.0
    static let lines = [
        LyricLine(time: 2.5, text: "we carry little lanterns through the midnight rain"),
        LyricLine(time: 7, text: "every window hums a different colour"),
        LyricLine(time: 11.5, text: "hold on"),
        LyricLine(time: 15, text: "the whole city is dancing slowly")
    ]
}

// MARK: - Style: Melt

/// Finds drum hits in sound by listening for sudden jumps in the low notes.
struct BeatFinder {
    private var low1: Float = 0, low2: Float = 0
    private var level = 0.0, trail = 0.0, loud = 0.0
    private var sinceLast = 9.0

    /// Returns how strong a beat is if one starts in this piece of sound.
    mutating func listen(_ samples: UnsafePointer<Float>, frames: Int, channels: Int, rate: Double) -> Double? {
        guard frames > 0, channels > 0, rate > 0 else { return nil }
        let keep = Float(1 - exp(-2 * Double.pi * 120 / rate))
        var peak: Float = 0
        for i in 0..<frames {
            low1 += keep * (samples[i * channels] - low1)
            low2 += keep * (low1 - low2)
            peak = max(peak, abs(low2))
        }
        let dt = Double(frames) / rate
        sinceLast += dt
        level = max(Double(peak), level * exp(-dt / 0.09))
        let rise = level - trail
        trail += (level - trail) * (1 - exp(-dt / (level > trail ? 0.10 : 0.05)))
        loud = max(loud * exp(-dt / 4), level)
        guard level > 0.004, rise > 0.30 * loud, sinceLast > 0.27 else { return nil }
        sinceLast = 0
        return min(1, 0.35 + rise / loud)
    }
}

enum PhotoMood {
    /// How much a cover can melt and still look like itself. Faces and busy covers get less.
    static func melt(_ pixels: [Tone], side: Int, hasFace: Bool) -> Double {
        guard side > 1, pixels.count >= side * side else { return 1 }
        var sum = 0.0
        for y in 0..<(side - 1) {
            for x in 0..<(side - 1) {
                let here = pixels[y * side + x].b
                sum += abs(here - pixels[y * side + x + 1].b) + abs(here - pixels[(y + 1) * side + x].b)
            }
        }
        let detail = sum / Double((side - 1) * (side - 1) * 2)
        return min(1.2, max(0.5, 1.25 - 8 * (detail - 0.02))) * (hasFace ? 0.6 : 1)
    }
}
