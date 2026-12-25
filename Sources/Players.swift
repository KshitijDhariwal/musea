// Players.swift: the music apps Muséa can follow.
import AppKit

enum Player: String, CaseIterable {
    case music, spotify

    var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }
    var name: String { self == .music ? "Apple Music" : "Spotify" }
    var notification: Notification.Name {
        Notification.Name(self == .music ? "com.apple.Music.playerInfo" : "com.spotify.client.PlaybackStateChanged")
    }
    var app: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first }
    var running: Bool { app != nil }
    var other: Player { self == .music ? .spotify : .music }

    /// Reads the state, position and song. Music gives the length in seconds, Spotify in milliseconds.
    var script: String {
        let app = self == .music ? "Music" : "Spotify"
        let length = self == .music ? "c.duration()" : "c.duration() / 1000"
        return """
        (() => {
          const m = Application('\(app)');
          if (!m.running()) return JSON.stringify({state: 'stopped'});
          const r = {state: String(m.playerState())};
          try { r.pos = m.playerPosition(); r.t = Date.now(); } catch (e) {}
          try {
            const c = m.currentTrack;
            r.name = c.name(); r.artist = c.artist(); r.album = c.album(); r.duration = \(length);
          } catch (e) {}
          return JSON.stringify(r);
        })()
        """
    }

    /// Blocking, so call it off the main thread. The first call waits for the permission prompt.
    func read() -> (reading: MusicReading?, error: String) {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", script]
        p.standardOutput = out
        p.standardError = err
        let finished = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in finished.signal() }
        do { try p.run() } catch { return (nil, "\(error)") }
        // A read waiting on a permission prompt would hold everything up, so give up after a few seconds.
        if finished.wait(timeout: .now() + 6) == .timedOut {
            p.terminate()
            return (nil, "timed out (waiting for permission?)")
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (try? JSONDecoder().decode(MusicReading.self, from: data), errText)
    }

    /// Things Muséa can ask the player to do.
    enum Action {
        case playPause, next, previous
        case seek(Double)

        var name: String {
            switch self {
            case .playPause: return "play/pause"
            case .next: return "next"
            case .previous: return "previous"
            case .seek(let t): return String(format: "seek to %.1f", t)
            }
        }
    }

    /// Sends a command to the player in the background. Uses the same Automation permission as reading.
    func perform(_ action: Action, done: @escaping @Sendable () -> Void = {}) {
        let app = self == .music ? "Music" : "Spotify"
        let body: String
        switch action {
        case .playPause: body = "m.playpause();"
        case .next: body = "m.nextTrack();"
        // Music's own back button: to the start of the song, or the one before if it has only just begun.
        case .previous: body = self == .music ? "m.backTrack();" : "m.previousTrack();"
        case .seek(let t): body = "m.playerPosition = " + String(format: "%.2f", max(0, t)) + ";"
        }
        let script = "(() => { const m = Application('\(app)'); if (!m.running()) return 'not running'; \(body) return 'ok'; })()"
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process(), err = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-l", "JavaScript", "-e", script]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = err
            let finished = DispatchSemaphore(value: 0)
            p.terminationHandler = { _ in finished.signal() }
            do { try p.run() } catch { log("control: could not run: \(error)"); return }
            if finished.wait(timeout: .now() + 6) == .timedOut {
                p.terminate()
                log("control: \(app) did not answer (waiting for permission?)")
            } else if p.terminationStatus != 0 {
                let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                log("control: \(app) said no: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            done()
        }
    }

    /// What a player's own broadcast says. Each app names things a little differently.
    struct Note {
        var state: String
        var song: Song?
        var position: Double?
        var trackID = ""
    }

    func parse(_ info: [AnyHashable: Any]) -> Note {
        let state = (info["Player State"] as? String ?? "").lowercased()
        var song: Song?
        if let title = info["Name"] as? String, !title.isEmpty {
            let lengthKey = self == .music ? "Total Time" : "Duration"
            let milliseconds = (info[lengthKey] as? NSNumber)?.doubleValue ?? 0
            song = Song(title: title, artist: info["Artist"] as? String ?? "",
                        album: info["Album"] as? String ?? "", duration: milliseconds / 1000)
        }
        let position = self == .spotify ? (info["Playback Position"] as? NSNumber)?.doubleValue : nil
        return Note(state: state, song: song, position: position, trackID: info["Track ID"] as? String ?? "")
    }

    /// The cover from Spotify's public page for the track. Needs no permission.
    static func spotifyCover(trackID: String) async -> Data? {
        let id = trackID.split(separator: ":").last.map(String.init) ?? ""
        guard !id.isEmpty, !trackID.hasPrefix("spotify:local:") else { return nil }
        var c = URLComponents(string: "https://open.spotify.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: "https://open.spotify.com/track/" + id)]
        guard let url = c.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Musea", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let thumb = json["thumbnail_url"] as? String else {
            log("artwork: Spotify page gave no picture")
            return nil
        }
        // Ask for the 640-pixel version of the same picture.
        let big = thumb.replacingOccurrences(of: "ab67616d00001e02", with: "ab67616d0000b273")
        for link in [big, thumb] {
            if let u = URL(string: link), let (img, r) = try? await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: 10)),
               (r as? HTTPURLResponse)?.statusCode == 200 { return img }
        }
        return nil
    }

    /// The cover's web address, which Spotify gives for the current song. Needs the Automation permission.
    static func spotifyArtwork(title: String) async -> URL? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let script = """
                (() => {
                  const s = Application('Spotify');
                  if (!s.running()) return '';
                  const c = s.currentTrack;
                  return c.name() === \(Player.jsString(title)) ? c.artworkUrl() : '';
                })()
                """
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-l", "JavaScript", "-e", script]
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { done.resume(returning: nil); return }
                let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                p.waitUntilExit()
                done.resume(returning: text.hasPrefix("http") ? URL(string: text) : nil)
            }
        }
    }

    static func jsString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }
}
