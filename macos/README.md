# Quran Align Studio for macOS

Drag one recitation mp3 or a whole folder onto the window. Each file becomes a row that
converts on its own:

- **Chips** appear as soon as the engine knows them: per-ayah or whole-surah audio, which
  surah, and whether a Basmala or Isti'adha opens the file. The first guess shows faintly
  (dashed) until it is confirmed.
- **A smooth progress bar** follows the engine's per-file progress (which never goes back),
  gliding between events, with the current ayah beside it.
- **Self-check** (Settings, on by default): after the blue conversion bar fills, a second,
  green-teal bar fills while the file is checked, then the row shows *Verified* or
  *Review N*. Review opens the list of flagged spots, each with its 3-second clip.
- **Output format** in the toolbar: QUL by default, other QUL shapes, SRT, WebVTT, full
  JSON, or your own. *Custom Format…* opens an editor with a live preview of Surah Al-Ikhlas
  (sample timings) in your format; saved formats join the menu.
- **Output folder** of your choice. JSON only by default; cutting surah recordings into
  per-ayah mp3s is a setting.
- Rows have a fixed height and every part has its slot from the start, so nothing jumps as
  results arrive. Motion follows the system's *Reduce motion* setting.

Everything runs on your Mac. See [../docs/engine.md](../docs/engine.md) for how the app finds
and runs the engine.

## Requirements

- macOS 14 Sonoma or later; Xcode 16 to build
- the quran-align engine, installed once:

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
runner, runs the tests and uploads an ad-hoc signed `Quran Align Studio.app` as an
artifact. That app is not notarized: open it with right-click > Open the first time.

## Layout

| Path | |
|---|---|
| `Sources/StudioCore/` | no UI: finding and running the engine (`Engine.swift`, `EngineRunner.swift`), progress events (`EngineEvent.swift`), CLI arguments (`AlignSettings.swift`), custom format specs and their preview (`FormatSpec.swift`, `JSONValue.swift`, `SampleData.swift`), the self-check review list (`Review.swift`) |
| `Sources/QuranAlignStudio/Model/` | the queue (`StudioModel`) and one row's state (`FileItem`) |
| `Sources/QuranAlignStudio/Views/` | window, rows, chips, progress bars, format picker and editor, review sheet, settings; motion and colours in `Motion.swift` |
| `Tests/StudioCoreTests/` | events, arguments, JSON, format preview, review list |

## How a batch runs

One engine process at a time works through the files that are waiting, `--jobs N` of them
side by side (Settings, *Files at once*). Files dropped during a run wait for the next one, so
two runs never write the same folder at once. Rows are matched to events by file path.
Per-file results stay in `OUT/.quran-align/`, so with *Skip files already converted* on, a
file converted before with the same settings is skipped (the CLI's `--resume`).

## Status

0.1 was written in a cloud sandbox without Xcode: the Swift has not been compiled there.
CI on a macOS runner is what builds and tests it. Not yet tried end to end with a real
recitation, which needs the engine and its model on a Mac.

Next: a bundled engine (docs/engine.md), a waveform in the review sheet, drag a finished row
out as its JSON, app icon.
