# Quran Align Studio

Desktop apps for [quran-align](https://github.com/moustafacheng/quran-align): drop in Quran
recitation audio, get exact ayah and word timestamps (QUL / Tarteel `data.json` by default),
made offline on your own computer.

| Folder | What |
|---|---|
| [`macos/`](macos) | the native macOS app (SwiftUI, macOS 14+) |
| [`docs/`](docs) | notes shared by the apps, such as [how the engine is run](docs/engine.md) |

Apps for other systems can sit next to `macos/` later. The alignment logic lives only in the
quran-align library; the apps are front ends to its CLI.

> **Status: 0.1, first build.** Not yet run against real recitations; see
> [macos/README.md](macos/README.md#status).

MIT licensed, see [LICENSE](LICENSE).
