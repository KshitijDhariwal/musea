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
        do { try p.run() } catch { return (nil, "\(error)") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (try? JSONDecoder().decode(MusicReading.self, from: data), errText)
    }

    /// What a player's own broadcast says. Each app names things a little differently.
    struct Note {
        var state: String
        var song: Song?
        var position: Double?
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
        return Note(state: state, song: song, position: position)
    }

    /// The cover's web address, which Spotify gives for the current song.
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
