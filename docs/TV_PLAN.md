# Sonar on Samsung TVs

Status: steps 0 to 2 done. Sonar signs in and plays on the TV, and the
remote reaches everything: Back, the media keys, sliders, the focus
highlight, menus and dialogs, the Now Playing grid and lean-back, and typing
through `tv_keyboard_tizen`, with tests at the TV's 1920x1080
(`test/tv_*_test.dart`). Step 3 in part: Connect works from the TV (the TV
as a player your phone can control), and crossfade is off on the TV by
design (below); a larger couch-sized scale, long-session stability and
memory are still to do. Step 4: the README has the build-it-yourself
section; the release notes don't mention the TV yet.

## How it's built

- **`tv/`** is a small Flutter app that depends on Sonar itself
  (`sonar: path: ..`) and adds only what a TV needs: the Tizen runner (C#),
  Samsung's `_tizen` plugin packages, the TV player and the TV's sqlite3.
  The TV's packages need Flutter 3.44 or later (flutter-tizen brings its
  own), so keeping them out of the main `pubspec.yaml` leaves the phone and
  PC builds on their Flutter.
- **`--dart-define=SONAR_TV=true`** sets `isTv` (`lib/core/platform.dart`).
  A TV calls itself Linux, so it already gets the desktop layout; `isTv` is
  for what has to differ (the font's package name, later the TV scale).
- **audio_service** needs nothing: it does nothing on Linux, which is what a
  TV is to Dart. **audio_session** ignores platforms it doesn't know.
- **The database:** `AppDatabase.openExecutor` lets tv/ open `sonar.sqlite`
  itself, on a background isolate that loads the TV's `libsqlite3.so.0`.

Build and install (TV in developer mode, certificate profile made):

```bash
cd tv
flutter-tizen run --release --dart-define=SONAR_TV=true
```

Samsung TVs run Tizen, not Android, so the phone APK can't be installed on
them. Samsung Research maintains [flutter-tizen](https://github.com/flutter-tizen/flutter-tizen),
a Flutter build for Tizen that supports TVs from 2021 (Tizen 6.0) onwards.
Sonar's screens and logic carry over; the plugins below don't.

## What carries over and what doesn't

| Package | On Tizen | TV plan |
|---|---|---|
| flutter_riverpod, go_router, dio, crypto, palette_generator | pure Dart | as is |
| path_provider, flutter_secure_storage, connectivity_plus | Samsung port | add the `_tizen` package |
| cached_network_image, flutter_cache_manager | sqflite + path_provider, both ported | add `sqflite_tizen` |
| just_audio | no port | `packages/just_audio_tizen` (below) |
| audio_service, audio_session | no port | nothing needed (no-op on Linux); the remote's media keys go to the handler directly |
| drift (sqlite3 over FFI) | no port of sqlite3_flutter_libs | the TV's own `libsqlite3.so.0` (works, see spike results) |
| background_downloader | no port | its pure-Dart desktop downloader would run, but downloads stay hidden (desktop layout) |

### The player: `packages/just_audio_tizen`

The app's player (`lib/audio/audio_handler.dart`: queue, crossfade, the
second "tail" player) is written against just_audio. Rather than rewrite it,
the TV gets its own just_audio platform, the way Windows got
`packages/just_audio_windows`. It's all Dart, on top of Samsung's
`audioplayers_tizen` (the TV's media player, proved in the spike), so there
is no new native code:

- The playlist, current index and repeat modes live on the Dart side; the
  TV's player holds the current item. When it ends, the next one opens.
- Opening a new queue reports "loading"; moving between items reports
  "buffering", because just_audio drops seeks while loading and a quick
  second skip must still work.
- An item the TV can't open becomes a just_audio error event
  (`PlayerException`, code 1), so the handler's skip-on-error still works.
- Position comes from just_audio's own clock, checked against the TV every
  second and corrected if it drifts by more than 300 ms.
- **No crossfade on the TV.** A Samsung TV stops the playing media player
  the moment a second one opens ("Player interrupted", seen in a spike), and
  a crossfade loads the next song on a second player ~20 s before the end:
  songs went quiet there. So the TV plays one song after another
  (`_wantsCrossfade` is false on the TV) and Settings hides crossfade.
- No gapless playback: opening the next item takes a moment (crossfade
  covers it).
- Tested against a stand-in for the TV's player that behaves like its source
  (`test/fake_tv.dart`), through the real just_audio `AudioPlayer`.

Formats: the TV player handles MP3, AAC and FLAC; anything else is asked from
Navidrome transcoded, as the app already can (`maxBitRate`).

## What the TV leaves out

- Downloads and offline play (streams only).
- Topping up Discover: the TV is treated like a phone, so a PC that's online
  does it. Keep and Remove still work.
- Android Auto browsing, Windows media keys.

## The TV screen and the remote

- Layout: the desktop shell (sidebar, player bar), scaled for viewing from
  the couch: bigger text, cover art and spacing.
- Every control reachable with the arrow keys, with a clear focus highlight,
  focused items scrolled into view, and nothing that only appears on hover.
- OK plays or opens, Back goes back (closes the player, then leaves
  screens), and the remote's play/pause, next and previous keys work
  everywhere.
- Server address: a TV can't join Tailscale, so the TV build (only) also
  accepts plain `http://` to a home-network address (10/8, 172.16/12,
  192.168/16; never a name), such as `http://192.168.1.20:4533`. The password
  never travels, only the salted token, but someone on the same network could
  capture that. Sonar Connect and Get music aren't reachable that way yet
  (their relays listen on the server's own machine only).
- Typing: Flutter's text boxes don't work with a remote (the arrows move
  the cursor, so the remote can't leave the box), and flutter-tizen's text
  input doubles what the SmartThings phone keyboard sends. That keyboard
  edits by replacing (delete everything, then the whole text, per
  keypress), and flutter-tizen only handles the "insert" half. So on the TV,
  fields are rows, and OK opens a typing screen that uses Sonar's own
  keyboard connection (`packages/tv_keyboard_tizen`, native, built with the
  app: it handles delete-surrounding and tells the keyboard the current
  text). The TV sign-in also looks for the server on the home network
  (`ServerFinder`: a no-login `rest/ping` on 4533/4040 across the TV's /24).
- Sign-in: typed once on the TV's on-screen keyboard (or the SmartThings
  app's keyboard on a phone). Signing the TV in from the phone is a possible
  later step, not in this plan.

## Installing it

Built and installed from a PC on the same network; not in Samsung's TV app
store.

- The TV in developer mode with the PC's address (Apps > App Settings,
  12345).
- The Tizen SDK (Samsung's CLI installer) with the TV packages, the .NET SDK,
  and flutter-tizen.
- A Samsung certificate profile: needs your Samsung account and the TV's
  DUID, so each TV owner makes their own. That's why release CI can't ship a
  TV build others could install; the README has "build it yourself" steps
  instead.
- `flutter-tizen run --release` (or `install`) over the network.

## Steps

0. **Tools and spikes.** Install the SDK, flutter-tizen and the certificate.
   On the TV: run the sample app; play a Navidrome stream with the Tizen
   player (MP3 and FLAC); open a drift database; check what
   `defaultTargetPlatform` and the screen size report; check the remote's key
   codes. Stop and re-plan if any of these fails.
1. **Sonar builds for Tizen.** `flutter-tizen create .` (adds `tizen/`); the
   `_tizen` packages; downloads and audio_service switched off on Tizen;
   drift on the TV's sqlite; `just_audio_tizen` with tests against a stand-in
   native side, as Windows has.
2. **Remote and TV layout.** Focus and arrow keys on every screen, the TV
   scale, media keys, Back. Screenshot tests at 1920x1080 with focus shown.
3. **Polish on the TV itself.** Crossfade, Connect (the TV as a player your
   phone can control), Discover, long-session stability, memory.
4. **Docs and release.** README TV section with install steps; the TV build
   added to the release notes as build-it-yourself.

## Spike results (2026-11-17, a 2024 Crystal UHD on Tizen 9.0, 32-bit ARM)

- **The runner must be C# (.NET).** A C++ runner installs and "launches" but
  never shows; Samsung TVs don't run native apps from outside developers.
  `flutter-tizen create` defaults to C#; never pass `--tizen-language cpp`.
- **Playback works.** audioplayers + audioplayers_tizen played an MP3 and a
  FLAC over plain HTTP; sound within ~1 s; seeking to the middle worked on
  both. The FLAC seek used a `Range` request (`bytes=N-`), so Navidrome's
  stream endpoint will do. The player reads well ahead of the play position.
- **The database works.** drift 2.31 + sqlite3 2.9.4 on the TV's own
  `libsqlite3` (3.44.0), loaded with `open.overrideFor(OperatingSystem.linux,
  ...)`; the app's data folder comes from path_provider_tizen.
- **The TV looks like Linux to Dart.** `defaultTargetPlatform` is
  `TargetPlatform.linux` and `Platform.isLinux` is true, so the app needs its
  own "this is a TV" flag (a build-time define) rather than platform checks.
- **Screen:** 1920x1080 physical at a device pixel ratio of 1.6, so layouts
  get 1200x675 logical pixels.
- **Network:** the app needs the `http://tizen.org/privilege/internet`
  privilege and the `tv` profile in `tizen-manifest.xml`.
- **Remote keys** (Samsung Smart Remote) arrive as ordinary Flutter key
  events: the arrows as `arrowUp/Down/Left/Right`, OK as `enter`, and
  Play/Pause as `mediaPlayPause`. So Flutter's default focus traversal and
  button activation work without key remapping.
- **Back arrives as Esc** (logical `escape`). If no widget takes the key,
  the embedder then sends "go back" (`popRoute`), which the router handles
  like Android's back button (checked on a two-screen spike). So nothing in
  the TV app may take Esc unless it has something of its own to close: the
  desktop "Esc closes the panel" shortcut only takes it on the TV while a
  side panel is open (`shortcutApplies`).
- **Sliders keep all four arrows** in Flutter's default navigation mode, so
  the remote got stuck on the first slider it reached (the player bar's seek
  or volume). On the TV, `ArrowsLeaveSlider` lets Up and Down move on; Left
  and Right still change the value. The player bar has no volume control on
  the TV (the remote sets the TV's volume).
- **Moving between the page, the sidebar and the player bar.** Every page
  is a focus scope, and Flutter stops the arrows at a scope's edge by
  default, so the remote could never leave the page. On the TV the tab pages
  use a route that hands the arrows to the surrounding layout at its edge
  (`_tabPage` in `router.dart`), and the sidebar and player bar are scopes of
  their own (`_RemoteArea`), because Flutter also counts cards scrolled out
  of sight behind the player bar as targets.
- **Cards and links** that only had a `GestureDetector` couldn't take focus
  at all (most of the home page). `Tappable` (`common.dart`) is the same
  GestureDetector elsewhere, and on the TV also takes focus, shows the
  highlight, and opens with OK.
- **Leaving the app pauses** on the TV (Home, another app, closing it): a TV
  has no lock-screen or notification controls to stop music playing out of
  sight. Phones and PCs keep playing.
- **Lean-back Now Playing** (TV and PC monitors, any wide window): after 8 s
  playing with nothing pressed, the controls fold away and the cover grows;
  lyrics stay, larger, on the backdrop (no lyrics showing: the cover moves to
  the middle). The first arrow or OK only wakes it; Back and the media keys
  act straight away (`lean_back.dart`).
- **Now Playing has a fixed grid** for the remote (`tv_player_nav.dart`),
  because Flutter's guess by position wandered into the Up next list and
  back out somewhere else. It opens on Play; Left and Right move along a
  row and stop at its ends (the heart joins the buttons on the TV); Up is
  the seek bar (Left and Right there jump 10 s), then the top row; Down is
  the Lyrics / Up next switch, and Right from Up next goes into the list
  (Left, Back, or Up past its top come out). Waking from lean-back puts the
  highlight on Play.
- **The highlight is white**, the UI's own colour (`theme.dart`): a white
  ring and a soft white lift on buttons, cards and the seek bar, a white
  pill with dark letters on the Lyrics / Up next switch, and a ring a little
  apart round Play, which grows a touch. A green tint got lost over the
  coloured scenes. Cards don't grow: carousels clip at their edges.
- **Menus, sheets and dialogs open on their first choice** on the TV
  (`tv_popup_focus.dart`). Flutter opens them with nothing highlighted
  (only a dropdown picks its current choice), so the first arrow guessed
  (Up landed on the last item) and OK did nothing. Back closes one and the
  highlight goes back to the button that opened it.
- **The lava lamp is a traced shape**, not blurred circles: the TV's
  graphics chip blurs at a fraction of the screen's size, so blur-and-
  sharpen came out soft and smeared there. `lavaOutline` traces where the
  blobs' combined pull is strong enough (marching squares) and the wax is
  one colour from the cover, lighter at the top.
- **Sonar Connect** from the TV goes to `http://<server>:4534` (a TV can't
  join Tailscale); the server opens Connect to the home network with
  `HOME_NETWORK_BIND=0.0.0.0` (server/README.md). The TV shows up as "TV".
- **Updating the app keeps the login only with `sdb install`.**
  `flutter-tizen install` uninstalls first, and that wipes the TV's key
  manager, where the login is kept.
- The remote's media keys (play/pause, next, previous, fast-forward,
  rewind) are Sonar's shortcuts on the TV only; a PC leaves them to the
  system.

## Open questions for the spikes

- Does the Flutter version flutter-tizen pins build Sonar's current
  dependencies, or do some need pinning?
- Gapless: the Tizen player may leave a short gap between songs; crossfade
  covers it if so.
- How does the Tizen player handle the stream's `Range` requests and long
  FLAC files (seeking)?
