# Visuals: loops, ambient mode and lyric scenes

Status: lyric scenes built (lava lamp, aurora, gradient drift; Settings >
Visuals > Moving background), with a lyrics stage in lean-back
(`scene_lyrics.dart`: one line at a time, each scene its own type and
entrance; own font each: Fredoka, Quicksand, DM Serif Display). Loops built:
server (`server/sonar_connect/visuals.py`: upload, ffmpeg conversion, index,
per-account, space cap, Range serving) and app (song menu > Loop video on
phones and PCs; `loop_backdrop.dart` plays the loop behind Now Playing on
every device, the TV included; lean-back gives a loop the whole screen with
the song's name in the corner). Not yet: cutting clips to loop seamlessly,
Settings list of loops, lyrics over loops.

## What the TV spike found (2026-11-18, Tizen 9.0 TV)

- **Fragment shaders draw nothing on the TV.** `FragmentProgram` loads, but
  even a one-line solid-red shader paints nothing (the same shaders render on
  the PC). So scenes are plain Canvas drawing instead of `.frag` files: a
  lava lamp is soft circles, blurred, then sharpened again with an alpha
  threshold (`ColorFilter.matrix`), so blobs merge; aurora is blurred bands;
  gradient drift is radial gradients. Half the screen of lava + aurora plus
  a playing video held about 60 fps (raster about 16 ms); scenes are capped
  at 30 fps.
- **Video works.** `video_player` + `video_player_tizen` played a 1080p H.264
  MP4 over the network and looped it (`setLooping`) every 6 s, fetched once,
  at 60 fps next to the animation. Seamless-ness at the loop point still to
  be checked by eye.

Something to look at while music plays, on the phone's Now Playing, a PC's
second monitor or the TV:

1. **Loops**: short videos or GIFs the owner adds, for an album, an artist,
   one song, or a general pool.
2. **Lyric scenes**: when there's no loop, Sonar makes a moving background
   itself (lava lamp, aurora, drifting gradient...) in the album's colours,
   with the synced lyrics on top in a matching style.
3. **Ambient mode**: full screen, no controls, for a screensaver, a second
   monitor or the TV.

## What Sonar has already

- Synced lyrics (LRC lines with times) from LRCLIB: `lib/data/lyrics`,
  shown in `lyrics_sheet.dart`.
- The cover's colours: `palette_generator` in `widgets/cover_art.dart`.
- Sonar Connect on the server, with its own `/state` folder and sessions
  (`server/sonar_connect`), reachable by every device.
- Connect already shows one device what another is playing
  (`connect/remote_player.dart`), which is what a second screen needs.

## 1. Loops

**Adding one.** On the album, artist or song page (and Settings > Visuals
for the general pool): "Add a loop", pick a video or GIF from the device.
It's uploaded to Connect, so every device and the TV get it.

**On the server.** Connect keeps loops in `/state/visuals/` with an index
(`visuals.json`: id, what it's for, length, size, who added it). On upload
it converts the file once with ffmpeg into one shape every device can play:
H.264 MP4, no sound, at most 1080p, at most 30 seconds, cut to loop, plus a
still frame for lists. GIFs are converted too: they're many times larger
than the same clip as MP4. Limits: 50 MB per upload, a total space cap set
in Settings.

**Which one plays.** The most specific: the song, then the album, then the
artist, then the general pool (picked at random, a different one each song)
if the owner turned the pool on. Several loops for one album take turns.

**Playing it.** One video player for every platform: `video_player`
(Android, iOS), `video_player_win` (Windows), Samsung's
`video_player_tizen` / `video_player_avplay` (TV). Loops are cached on the
device after the first play. Spike first: smooth looping without a flash at
the seam on each platform.

**Removing / replacing.** From the same page; the server deletes the file.

## 2. Lyric scenes

Drawn live by the app (nothing is rendered ahead or uploaded), so it costs
no space and works for every song.

**Backgrounds** drawn with Canvas (`lib/ui/widgets/scenes.dart`; shaders
don't draw on Samsung TVs, see above), coloured from the cover's palette:

- Lava lamp: slow blobs that merge and split.
- Aurora: soft bands drifting across.
- Gradient drift: two or three colours slowly moving.
- Bokeh: out-of-focus lights floating up.
- Waves: layered lines rolling.
- Starfield: slow points in the album's darkest colour.

**Matching the song.** The style is picked from the song's id, so the same
song always gets the same scene, and the owner can change it ("Try another"
or pin a style for the song, album or everywhere). Movement speed follows
the song's BPM when the tags have one (OpenSubsonic `bpm`), otherwise a slow
default. No audio analysis: the players don't expose the sound to Dart, and
it isn't needed for a calm background.

**Lyrics on top.** The current line large, the next one faded below, eased
in on its time; a short pause shows "♪". Each style has its own type: a
rounded font for lava lamp, a light wide one for aurora, and so on (three or
four bundled fonts, under 1 MB together). Text always gets a soft shadow or
dark band so it's readable on any colour. Without synced lyrics: the scene
with the title and artist, no lyrics.

**On loops too.** Lyrics can also be shown over a loop (a setting, off by
default).

**Cost.** Capped at 30 frames a second, stopped whenever the screen or app
is hidden, and on phones only while the screen is on; battery saver turns
scenes into the still gradient.

## 3. Where visuals show

- **Now Playing**: a "Visuals" switch puts the loop or scene behind the
  controls, in place of the big cover.
- **Ambient mode**: full screen, controls hidden until a tap, mouse move or
  remote press. Starts by itself after a few idle minutes while music plays
  (on the TV and PC; on phones only while charging), each one a setting.
- **PC second monitor**: "Open visuals" opens a full-screen window on the
  monitor of your choice while the main window stays usable. Spike: Flutter's
  multi-window support on Windows; if it isn't ready, the main window goes
  full screen on that monitor instead.
- **Any device as a second screen**: a tablet, old phone or the TV can
  "Show what's playing on the PC": visuals and lyrics follow the PC's player
  through Connect, without playing sound itself.

## Not in this

- Making lyric videos as files to share (render frames, encode with ffmpeg on
  the server). Possible later step: the scenes already draw everything
  needed.
- Downloading loops from the internet. Owners add their own files.
- Visuals that react to the sound itself.

## Steps

0. **Spikes**: a looped MP4 on Android, Windows and the TV; one shader on
   all three; the multi-window check on Windows.
1. **Lyric scenes** in Now Playing: three styles, lyrics on top, palette
   colours, BPM speed, style picking and pinning. Screenshot tests per style.
2. **Ambient mode**: full screen, idle start, settings; on the TV once the
   TV app runs.
3. **Loops on the server**: upload, ffmpeg conversion, index, delete, space
   cap, tests in `server/sonar_connect`.
4. **Loops in the app**: add / remove on album, artist and song pages, the
   general pool, caching, choosing which one plays.
5. **Second screens**: the PC visuals window, and "Show what's playing on the
   PC" on other devices.
6. The remaining styles.
