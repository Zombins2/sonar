# Sonar

A music player for your own music server. Sonar plays from
[Navidrome](https://www.navidrome.org/) (or any server that speaks the
Subsonic API) on **Android**, **Windows**, **iPhone** and **Samsung TVs**
(Tizen, build it yourself).

It's a hobby project, shared as-is under the MIT license: take it, change it,
make it yours. There's no support promise and no app store listing.

## What it does

- **Browse and play** your library: albums, artists, playlists, genres,
  favorites, search. Gapless playback, a Spotify-style queue ("Play next",
  "Add to queue"), shuffle and repeat, a sleep timer.
- **Lock screen, notification and headset controls**, and **Android Auto**.
- **Offline:** download albums and playlists (on Wi-Fi only unless you say
  otherwise) and play them with no connection. Browsing works from cache when
  the server is out of reach.
- **Lyrics:** synced lyrics scroll along and can be tapped to jump. When the
  server only has plain lyrics, timed ones can be fetched from LRCLIB (can be
  turned off).
- **Lyric scenes:** a moving background in the cover's colours (lava lamp,
  aurora or a drifting gradient) behind Now Playing. On a TV or a wide PC
  window the controls fold away after a few seconds and the synced lyrics
  play over it, a line at a time. Settings > Visuals > Moving background.
- **Loops** (with Sonar Connect): short videos or GIFs you add for a song,
  its album, its artist or any song (song menu > **Loop video**), played
  behind Now Playing on every device. The server converts each one once with
  ffmpeg.
- **Quality caps** for Wi-Fi and mobile data, and scrobbling (play counts,
  and Last.fm / ListenBrainz if your server is set up for them).
- **Windows desktop app** with media keys, the Windows media overlay, and
  crossfade / ReplayGain.
- **Samsung TV app** (build it yourself, below): the desktop layout, driven
  with the remote.
- **Sonar Connect** (optional, small server add-on): your phone and PC see
  what each other is playing, control each other, and hand playback over.
- **Get music** (optional, server add-on): search for albums you don't have,
  download them through [Soulbeet](https://github.com/terry90/soulbeet), and
  watch them land in your library. Before you search, it suggests albums by
  artists like the ones you play most. Hidden unless you set it up.
- **Discover** (optional, with Get music): songs you don't have, by artists
  like the ones you play, downloaded to their own folder for you to try. Keep
  the ones you like (they move into your library) and remove the rest. You
  set how many songs and how much space it may use.

## Set up the server (one installer)

Sonar plays from a music server on your own computer. The installer in
[`server/`](server/README.md) sets everything up in Docker:

- **Navidrome**, the music server, reading your music folder (skip it if you
  already run Navidrome);
- **Sonar Connect** (on by default): your phone and PC see what each other is
  playing, control each other, and hand playback over;
- **Get music** (off unless you choose it): find and download albums you
  don't have, through [Soulbeet](https://github.com/terry90/soulbeet) and
  Soulseek, behind a VPN;
- an **https address** for your phone, through
  [Tailscale](https://tailscale.com/) (free).

You need [Docker](https://www.docker.com/products/docker-desktop/), and
Tailscale on the server and your phone. Then download this repository and run
**`server\install.cmd`** (Windows, double-click) or **`bash server/install.sh`**
(Mac / Linux). It asks a few questions, each with a default, and ends by
printing the address and login to type into Sonar. Run it again any time to
add Get music or change something. Details: [`server/README.md`](server/README.md).

Already have Navidrome? Sonar works with any Navidrome or Subsonic server
that has an `https://` address (Sonar refuses plain `http://` except on the
same computer, because your login goes over it). Use an ordinary, non-admin
user for the app.

## Install the app

Download from the [Releases](../../releases) page:

- **Android:** `app-arm64-v8a-release.apk` for almost every phone made since
  2017. Open it to install (allow installs from your browser or file manager
  when asked).
- **Windows:** unzip `sonar-windows.zip` anywhere and run `sonar.exe`.
- **iPhone:** `sonar-ios.ipa`, see below.
- **Samsung TV:** no download; build it yourself
  ([Samsung TV](#samsung-tv), under Building from source).

Then log in with your server address, username and password. **Get music**
appears by itself when the server has it.

### iPhone

Sonar isn't on the App Store, so an iPhone takes it the way it takes any app
you build yourself: signed with your own (free) Apple ID. The iPhone version
needs iOS 14 or later, and is new and less tried than Android and Windows: please open an issue if
something doesn't work.

**From a Windows PC or a Mac, with [AltStore](https://altstore.io/)** (free):

1. Install AltServer on your computer and AltStore on your iPhone, following
   AltStore's own guide (on Windows it needs iTunes and iCloud from Apple's
   website, not the Microsoft Store versions).
2. Download `sonar-ios.ipa` from Releases, then in AltStore on the phone tap
   **+** and pick it (or use AltServer's **Sideload .ipa** with the phone
   plugged in).
3. On iOS 16 or later, turn on **Settings > Privacy & Security > Developer
   Mode** when asked.

With a free Apple ID the app has to be re-signed every 7 days. AltStore does
that by itself over Wi-Fi while AltServer runs on your computer. (With a paid
Apple Developer account a signature lasts a year.)

**From a Mac with Xcode:** build it yourself (below), open
`ios/Runner.xcworkspace`, pick your Apple ID under Runner > Signing &
Capabilities > Team, and run it on the phone plugged in.

> Get music: you are responsible for what you download and share. Soulseek is
> a peer-to-peer network: share only what you have the right to share, and
> respect the law where you live. How Sonar talks to Soulbeet:
> [`docs/SOULBEET_PLAN.md`](docs/SOULBEET_PLAN.md).

## Building from source

You need [Flutter](https://docs.flutter.dev/get-started/install) (3.41 or
newer), plus Android Studio for Android, Visual Studio 2022 with "Desktop
development with C++" for Windows, or a Mac with Xcode for iPhone.

```
flutter pub get
flutter build apk --release --split-per-abi   # build/app/outputs/flutter-apk/
flutter build windows --release               # build/windows/x64/runner/Release/
flutter build ios --release                   # on a Mac; or open ios/Runner.xcworkspace
```

Releases are built by GitHub Actions (`.github/workflows/release.yml`): push
a tag like `v1.2.0` and it builds all three and publishes them. Android
release APKs are signed with the project's release key (`android/key.properties`
locally, two repository secrets on GitHub); without one, release builds use
your debug key.

To pre-fill your server on the login screen:
`--dart-define=SONAR_SERVER=https://music.example.com`.

If Flutter can't find a JDK, point it at Android Studio's:
`flutter config --jdk-dir "<Android Studio>/jbr"`.

`packages/` holds patched copies of three plugins the Windows build uses
(what was changed and why: [`packages/PATCHES.md`](packages/PATCHES.md)),
and Sonar's own two TV packages, `just_audio_tizen` and `tv_keyboard_tizen`.

### Samsung TV

Samsung TVs run Tizen, not Android, so the TV app is built with
[flutter-tizen](https://github.com/flutter-tizen/flutter-tizen) (TVs from
2021, Tizen 6.0, onwards) and installed from a PC on the same network. There
is no download: the signing certificate needs your Samsung account and your
TV's ID, so each TV owner makes their own. [`tv/README.md`](tv/README.md) is
the TV app; [`docs/TV_PLAN.md`](docs/TV_PLAN.md) has the design and the
setup. You need:

- the TV in developer mode with your PC's address (Apps > App Settings,
  12345);
- the Tizen SDK (Samsung's CLI installer) with the TV packages, the .NET SDK,
  and flutter-tizen;
- a Samsung certificate profile.

```
cd tv
flutter-tizen run --release --dart-define=SONAR_TV=true
```

A TV can't join Tailscale, so the TV app (only) also accepts a plain
`http://` home-network address, such as `http://192.168.1.20:4533`; open
the server to your home network first ([`server/README.md`](server/README.md),
"A TV on the home network"). Updating the app keeps your login only when
installed with `sdb install`: `flutter-tizen install` uninstalls first, which
signs the TV out. The TV app streams only (no downloads) and has no
crossfade.

### Tests

```
flutter test                                   # unit and widget tests
flutter test integration_test -d windows       # the real Windows app against a fake server
flutter test test/visual --dart-define=SCREENSHOTS=true   # screenshots of every screen, in build/screens/
cd server/sonar_connect && python -m unittest -v test_relay test_discover test_visuals
```

The loop tests (`test_visuals`) need `ffmpeg` and `ffprobe` on the PATH.

### Code layout

```
lib/
  data/subsonic/   Subsonic API client (token auth, typed models)
  data/db/         drift database: response cache and saved state
  data/auth/       logins in secure storage
  data/soulbeet/   Get music: Soulbeet client, source picking, download flow
  data/deezer/     Get music: searching Deezer's catalogue
  data/musicbrainz/  Get music: MusicBrainz search, and what's picked as a release
  data/discover/   Discover: songs downloaded to try, then kept or removed
  data/lyrics/     synced lyrics from LRCLIB
  audio/           player (just_audio + audio_service), Android Auto menus
  downloads/       offline downloads of albums, playlists and songs
  connect/         Sonar Connect client, and loops
  state/           Riverpod providers
  core/            theme, routes, navigation, lyric scene styles
  ui/              screens and widgets
tv/                     the Samsung TV app: Tizen runner and TV-only packages (tv/README.md)
packages/               patched Windows plugins, and Sonar's own TV player and keyboard
server/                 the server installer and Docker setup (server/README.md)
server/sonar_connect/   the Sonar Connect relay, Discover and loops (Python standard library, ffmpeg)
docs/                   design notes
```

After changing `lib/data/db/database.dart`, regenerate the database code with
`dart run build_runner build`. Format with `dart format lib test` (line width
120).

## Notes and troubleshooting

- **Login:** Sonar sends `t = md5(password + salt)` with a fresh salt on every
  request, as the Subsonic API asks. The password is never put in a URL and
  is stored in the system's secure storage.
- **Get music searches** send only the words you type: to Deezer's public
  search (no account or key), else to MusicBrainz. What you open is looked up
  on MusicBrainz by its barcode, as beets files music by MusicBrainz. If what
  you want isn't in Deezer's results, **Search MusicBrainz** below them
  searches there alone, for rare and older music no shop sells.
- **Get music suggestions** send Deezer the names of your four most played
  artists, to find artists their listeners also play. Nothing else about your
  library or listening leaves your server.
- **Discover** (off until you turn it on in Settings) sends Deezer the same
  artist names, plus the names of the artists it finds, to get their most
  played songs. It then downloads those songs from Soulseek by itself, within
  the limits you set, through the server's VPN like any Get music download.
  The songs wait in their own Discover folder and library, away from your
  music, until you keep or remove each one (docs/DISCOVER_PLAN.md).
- **Navidrome on Windows (Docker Desktop):** keep Navidrome's cache on a Docker
  volume (`ND_CACHEFOLDER=/cache` on a named volume), not a Windows folder.
  On a Windows bind mount, cached files can't be read back, which breaks
  lower-quality streaming and some cover art.
- **Synced lyrics in a `SYNCEDLYRICS` tag** are ignored by Navidrome unless you
  add that tag to its lyrics aliases, then run a full rescan.
- **Android Auto** only lists sideloaded apps after you turn on **Unknown
  sources** in Android Auto's developer settings.

## License

MIT, see [`LICENSE`](LICENSE). Bundled third-party code keeps its own license:
the Figtree font (SIL Open Font License, `assets/fonts/OFL.txt`), the
lyrics fonts Fredoka, Quicksand and DM Serif Display (SIL Open Font License,
`assets/fonts/scenes/*-OFL.txt`) and the
three patched plugins in `packages/` (MIT and BSD-3-Clause, each with its
`LICENSE`). Sonar's own packages there, `just_audio_tizen` and
`tv_keyboard_tizen`, are under this repository's MIT license.
