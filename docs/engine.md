# How the app runs the engine

The alignment itself is the Python library and CLI
[quran-align](https://github.com/moustafacheng/quran-align) (with ffmpeg and a 19 MB ONNX
model). The Mac app is a front end: it starts `quran-align align ... --progress jsonl` as a
child process and draws its JSON progress events. Nothing is sent over the network; the only
download is the model, once.

## Where the app looks for `quran-align`

`EngineLocator` (macos/Sources/StudioCore/Engine.swift), in this order:

1. **Custom path** set in Settings > Engine. If there is no engine there the app says so,
   and does not quietly use another.
2. **Bundled** (the default for releases): `Quran Align Studio.app/Contents/Resources/engine/bin/quran-align`, with
   ffmpeg in the same `bin/` and the model in `engine/models/*.onnx` (passed to the CLI as
   `QURAN_ALIGN_MODEL_FILE`, so it never downloads anything).
3. **Installed**: `~/.local/bin` (pipx), `/opt/homebrew/bin`, `/usr/local/bin`,
   `~/Library/Python/3.x/bin` (pip --user), then `command -v quran-align` in the login
   shell, because apps opened from Finder do not get the Terminal's PATH.

The child process gets a PATH with Homebrew's folders (for ffmpeg) and `PYTHONUNBUFFERED=1`
so progress lines arrive as they happen.

## Choice: bundle everything (decided by Lien, 2026-12-16)

The app ships with its own engine, so it works right after download with nothing to install
and nothing to fetch. About 150 MB is fine. The installed CLI (option 3) stays as a fallback
for development.

[`macos/scripts/build-engine.sh`](../macos/scripts/build-engine.sh) fills `macos/build/engine/`
and the Xcode build copies it into the app:

| Part | Source |
|---|---|
| `python/` | relocatable CPython 3.12 from [python-build-standalone](https://github.com/astral-sh/python-build-standalone), with quran-align and its wheels (numpy, onnxruntime, quran-word-align) installed |
| `bin/quran-align` | a small launcher: runs that Python with `-I -u -X utf8`, puts `bin/` first on PATH and points `QURAN_ALIGN_MODEL_FILE` at the bundled model |
| `bin/ffmpeg`, `bin/ffprobe` | built from source (ffmpeg 7.1.1 + LAME), static, with only the audio demuxers, decoders, filters and the mp3 encoder the engine uses: a few MB instead of 64 MB each, and LGPL only |
| `models/*.onnx` | the 19 MB model, fetched and SHA-256 checked by `quran-align model --download` at build time |
| `LICENSES/` | what is bundled and under which licence |

The script also compiles all Python to bytecode at build time (the launcher runs Python with
`-B`, so nothing is ever written inside the signed app), checks ffmpeg with the exact commands
the engine uses, and writes `engine/ARCH`; on a Mac the engine can't run on, the app says so
and falls back to an installed CLI.

GitHub Actions builds it on an Apple silicon runner (cached per quran-align commit), runs the
bundled engine on four real ayahs (Al-Ikhlas, Alafasy, from everyayah.com) with nothing else
on PATH, checks the result with `quran-align validate`, then builds the app and uploads it.

Not done yet:

- **Intel Macs**: the engine is arm64 only. An x86_64 engine needs an Intel runner
  (`ARCH=x86_64`) and a universal or second app.
- **Signing**: everything is ad-hoc signed, which runs on Apple silicon but is not
  notarized. A downloaded build needs right-click > Open, and macOS may block the engine
  inside it until the quarantine flag is removed:
  `xattr -dr com.apple.quarantine "/Applications/Quran Align Studio.app"`. A smooth download
  needs an Apple Developer ID (paid account) to sign every binary with the hardened runtime
  and notarize the app.
- **Hosting**: CI artifacts last 90 days. Releases can go on GitHub Releases, or Cloudflare R2
  if they outgrow that.
- **Licences**: ffmpeg and LAME are LGPL in this build (no GPL parts enabled); they ship as
  separate programs with their licences and build configuration in `LICENSES/`.

## Stopping

Stop sends SIGINT, like Ctrl-C: the engine writes the formats for the files already done
(`run_done` with `interrupted`), and the rows still running or waiting show *Stopped*. The
toolbar says *Stopping…* until it has exited; if that takes more than 90 s it is terminated.
*Resume* then converts the stopped rows. Stopping also ends the ffmpeg that takes the audio out
of a video.

## Long lists of files

Files are named on the command line, which on macOS holds 1 MB: enough for a whole Quran of
ayah files in an ordinary folder. Longer lists are written to a temporary file and given with
`--files-from`, an option quran-align got in its second review (see its CHANGELOG).
