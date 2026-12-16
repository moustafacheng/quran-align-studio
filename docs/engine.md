# How the app runs the engine

The alignment itself is the Python library and CLI
[quran-align](https://github.com/moustafacheng/quran-align) (with ffmpeg and a 19 MB ONNX
model). The Mac app is a front end: it starts `quran-align align ... --progress jsonl` as a
child process and draws its JSON progress events. Nothing is sent over the network; the only
download is the model, once.

## Where the app looks for `quran-align`

`EngineLocator` (macos/Sources/StudioCore/Engine.swift), in this order:

1. **Bundled**: `Quran Align Studio.app/Contents/Resources/engine/bin/quran-align`, with
   ffmpeg in the same `bin/` and the model in `engine/models/*.onnx` (passed to the CLI as
   `QURAN_ALIGN_MODEL_FILE`, so it never downloads anything).
2. **Custom path** set in Settings > Engine.
3. **Installed**: `~/.local/bin` (pipx), `/opt/homebrew/bin`, `/usr/local/bin`,
   `~/Library/Python/3.x/bin` (pip --user), then `command -v quran-align` in the login
   shell, because apps opened from Finder do not get the Terminal's PATH.

The child process gets a PATH with Homebrew's folders (for ffmpeg) and `PYTHONUNBUFFERED=1`
so progress lines arrive as they happen.

## Choice for v0.1: installed CLI

**Marked choice: the first version uses a user-installed CLI** (option 3), set up once with

```sh
brew install ffmpeg pipx
pipx install git+https://github.com/moustafacheng/quran-align
quran-align model --download     # or the app's "Download Model" button
```

Why: the engine is still changing quickly, its users are developers, and this keeps the
app small and buildable without packaging Python. The app checks the engine at launch and
shows what is missing with a button for the model download.

The code already prefers a bundled engine, so shipping one later needs no app change, only a
build step that fills `macos/build/engine/` (the Xcode build copies it into the app if it
exists):

- a relocatable CPython from [python-build-standalone](https://github.com/astral-sh/python-build-standalone)
  (arm64 and x86_64), with `quran-align` and its wheels (numpy, onnxruntime) installed into it;
- a static ffmpeg build (LGPL or GPL, check the licence for redistribution);
- the model file;
- every Mach-O inside signed with the app's identity and the hardened runtime, then the app
  notarized.

Expect roughly 150 MB for the app. This step needs a Mac and has not been written yet.

## Stopping

Stop sends SIGINT, like Ctrl-C: the engine writes the formats for the files already done
(`run_done` with `interrupted`), and the rows still running show *Stopped*. If it has not
exited 15 s later it is terminated.
