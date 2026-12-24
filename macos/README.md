# Quran Align Studio for macOS

Drag one recitation mp3, a video (mp4, mov, mkv, webm), or a whole folder onto the window. Each file becomes a row that
converts on its own:

- **Chips** appear as soon as the engine knows them: per-ayah or whole-surah audio, which
  surah, and whether a Basmala or Isti'adha opens the file. The first guess shows faintly
  (dashed) until it is confirmed.
- **A smooth progress bar** follows the engine's per-file progress (which never goes back),
  gliding between events, with the current ayah beside it.
- **Self-check** (Settings, on by default): after the blue conversion bar fills, a second,
  green-teal bar fills while the file is checked, then the row shows *Verified* or
  *Review N* (or *Errors N*, for timings that cannot be right). Review opens the list of
  flagged spots, each with its 3-second clip.
- **Output format** in the toolbar: QUL by default, other QUL shapes, SRT, WebVTT, full
  JSON, or your own. *Custom Format…* opens an editor with a live preview of Surah Al-Ikhlas
  (sample timings) in your format; saved formats join the menu.
- **Output folder** of your choice. JSON only by default; cutting surah recordings into
  per-ayah mp3s is a setting.
- **Videos**: the audio track is saved as `OUT/from-video/<name>.mp3` (never over a file of
  yours; not taken out again while the video has not changed; 128 kbps constant bitrate, so
  players seek exactly), shown on the row as its own grey step, and that mp3 is aligned, so
  `audio_url` points at it.
- **Preview** (the gold play button on a finished row): a window that plays the file and
  lights up the Quran text as the timings say it is recited, drawn like the recitation videos:
  words still to come are dim, the word being recited fills with gold from the right as it
  is heard, stays gold a moment and settles to white; a repeated word turns gold again, and
  the ayah mark lights once its ayah is done. One ayah at a time (pages rise in and lift out)
  or every ayah in a list (⌘L). Drag or click the bar to move, Space plays and pauses, ←/→
  move 5 s, ⌥←/⌥→ by word, ⇧←/⇧→ by ayah, ⌘. stops, ⌘+/⌘- change the text size, and clicking a word
  plays from it. Hover a word for its times. Converting the file again brings the new timings
  into an open preview.
- Rows have a fixed height and every part has its slot from the start, so nothing jumps as
  results arrive. Motion follows the system's *Reduce motion* setting.

Everything runs on your Mac. See [../docs/engine.md](../docs/engine.md) for how the app finds
and runs the engine.

## Requirements

- macOS 14 Sonoma or later on Apple silicon; Xcode 16 to build
- nothing else: the engine (Python, quran-align, ffmpeg, model) is bundled in the app.
  To build that bundle yourself: `macos/scripts/build-engine.sh` (see
  [docs/engine.md](../docs/engine.md)). Without it, a dev build uses an installed CLI:

  ```sh
  brew install ffmpeg pipx
  pipx install git+https://github.com/moustafacheng/quran-align
  quran-align model --download
  ```

## Build and run

Quickest, from the Swift package:

```sh
cd macos
swift run QuranAlignStudio       # or: open Package.swift in Xcode and press Run
swift test                       # StudioCore tests
```

A full `.app` with its bundle id and icon slot comes from the XcodeGen spec:

```sh
brew install xcodegen
cd macos && xcodegen generate && open QuranAlignStudio.xcodeproj
```

CI ([.github/workflows/macos.yml](../.github/workflows/macos.yml)) builds both on a macOS
runner, runs the tests, builds the bundled engine and tries it on real audio, and uploads an
ad-hoc signed `Quran Align Studio.app` (engine inside) as an artifact. That app is not
notarized: after unzipping, run
`xattr -dr com.apple.quarantine "Quran Align Studio.app"`, then open it.

## Layout

| Path | |
|---|---|
| `Sources/StudioCore/` | no UI: the queue (`StudioModel.swift`), one row's state (`FileItem.swift`), which rows a run holds (`Batch.swift`), dropped folders (`DropScan.swift`), audio from videos and Ogg files (`AudioExtractor.swift`, `PlayableAudio.swift`), finding and running the engine (`Engine.swift`, `EngineRunner.swift`), progress events (`EngineEvent.swift`), CLI arguments (`AlignSettings.swift`), custom format specs and their preview (`FormatSpec.swift`, `JSONValue.swift`, `SampleData.swift`), the self-check review list (`Review.swift`), the preview's timings and word colours (`Preview.swift`) |
| `Sources/QuranAlignStudio/Model/` | the queue's file panels |
| `Sources/QuranAlignStudio/Views/` | window, rows, chips, progress bars, format picker and editor, review sheet, settings; motion and colours in `Motion.swift` |
| `Sources/QuranAlignStudio/Preview/` | the preview window: player, highlighted text, transport |
| `Fonts/` | Amiri Quran (SIL Open Font License 1.1, see `Fonts/OFL.txt`) for the preview's text. The King Fahd Complex Hafs font (KFGQPC HAFS Uthmanic Script) is used instead when it is installed on the Mac; its licence does not allow shipping it |
| `Tests/StudioCoreTests/` | the queue with a scripted engine (`QueueTests.swift`) and the real one, events, arguments, JSON, format preview, review list, preview timings |

## How the preview reads timings

The preview finds the file's record in `OUT/.quran-align/files/` and has the engine export
just that record (copied into an empty folder) with two small custom formats that carry each
word's text. So it shows exactly what this file produced, even if another file in the folder
covers the same surah. Times are from the start of the file that was aligned (for a video,
its extracted mp3).

## How a batch runs

One engine process at a time works through the files that are waiting, `--jobs N` of them
side by side (Settings, *Files at once*). Files dropped during a run, or asked for again with
*Try Again*, wait for the next one, so two runs never write the same folder at once. *Stop*
keeps what is done; *Resume* goes on with the rest. Rows are matched to events by file path.
Per-file results stay in `OUT/.quran-align/`, so with *Skip files already converted* on, a
file converted before with the same settings is skipped (the CLI's `--resume`), also when it is
dropped again. *Convert Again* always converts.

## Status

0.1. CI builds the app on a macOS runner, runs the tests, and drives the queue (convert, stop,
resume, skip) and the preview's timings with the bundled engine on four real ayahs. The windows
themselves have no automated tests.

Next: Developer ID signing and notarization, Intel support, a waveform in the review sheet, drag a finished row
out as its JSON, export the preview as a video.
