<p align="center"><img src="docs/icon.png" width="160" alt="Muséa icon"></p>

<h1 align="center">Muséa</h1>
<p align="center">Lyrics on your Mac's lock screen, in time with the music.<br><a href="https://kshitijdhariwal.github.io/musea/">kshitijdhariwal.github.io/musea</a></p>

Play a song in Apple Music or Spotify, lock your Mac, and the lyrics appear over your lock screen, word by word. The default style, **Melt**, lays the album cover under a thin liquid layer that moves with the song's real beat.

## Install

Open Terminal and paste:

```bash
curl -fsSL https://raw.githubusercontent.com/KshitijDhariwal/musea/main/install.sh | bash
```

Muséa opens a short welcome guide and then lives in your menu bar. After that it updates itself.

Needs macOS 15 or later, and Apple Music or Spotify.

## Styles

- **Melt**: the cover under moving liquid, with words that surface as they're sung
- **Fog**: the cover behind a fogged-up window; each word is wiped clear as it's sung
- **Your picture**: any photo you choose, with the lyrics over it
- **Bass**: for rap and heavy bass, with huge words and a cover that pumps like a speaker on every kick
- **More styles**: Painting (the song paints the cover in), Stardust, Constellation, Classy chaos and Surprise me

## Also

- **Floating lyrics**: lyrics above your windows while you work, with play and skip controls. Drag and resize it anywhere (menu bar icon → Floating Lyrics).
- **Lock screen controls**: move the mouse on the lock screen for previous, play/pause, next and a timeline (Settings → Music controls on the lock screen).
- **Fonts and clocks**: six lyric typefaces and five clock styles.
- **Rich menu**: the cover, progress and the current line, one click away.

## Permissions

- **Apple Music / Spotify** shows Muséa which song is playing and how far in it is.
- **Your Mac's sound** lets Melt hear the drums. Nothing is recorded or sent.

Lyrics come from [LRCLIB](https://lrclib.net) and covers from Apple Music or Spotify, looked up by the song's title and artist.

## Lyrics a little early or late?

Menu bar icon → **Lyrics Timing** → Earlier or Later. Muséa remembers it for each song.

## Remove

Menu bar icon → **Remove Muséa…**. This deletes the app, its settings and its permissions.

## Build it yourself

```bash
./build.sh            # makes build/Muséa.app
```

Needs Apple's Command Line Tools (`xcode-select --install`).

## Good to know

- **Muséa is a personal project, not an Apple-approved app.** It draws on the lock screen using a hidden part of macOS. That works today, but a future macOS update could break it until Muséa is updated.
- **Spotify:** use the desktop app. The web player in a browser can't be followed.
- **Privacy:** only the song's title and artist leave your Mac, to look up lyrics and covers. The beat is heard on your Mac and never recorded.
- **Something wrong?** Menu bar icon → Send Feedback… opens a GitHub issue with your recent log attached.

## Credits

Made by [KshitijDhariwal](https://github.com/KshitijDhariwal). The lock screen window technique comes from [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) (MIT). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

MIT License.
