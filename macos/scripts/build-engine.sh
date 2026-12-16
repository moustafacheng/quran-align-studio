#!/bin/bash
# Builds the engine that ships inside Quran Align Studio.app, into macos/build/engine:
#
#   engine/python/          relocatable CPython (python-build-standalone) with quran-align installed
#   engine/bin/quran-align  launcher the app runs
#   engine/bin/ffmpeg, ffprobe   small static builds made from source: only what quran-align uses
#   engine/models/*.onnx    the model, so the app never downloads anything
#   engine/LICENSES/        licences of what is bundled
#
# The Xcode build copies build/engine into the app's Resources when it exists
# (project.yml, "Embed bundled engine"). Runs on macOS; CI runs it on an arm64 runner.
#
# Settings (environment):
#   ARCH              aarch64 (default) or x86_64
#   PYTHON_VERSION    3.12 (default): newest 3.12.x in the chosen release
#   PBS_TAG           python-build-standalone release tag (default: latest)
#   QURAN_ALIGN_SPEC  what pip installs (default: git+https://github.com/moustafacheng/quran-align@main)
#   FFMPEG_VERSION    ffmpeg release built from source (default 7.1.1)
#   LAME_VERSION      LAME (mp3 encoder, for --cut and review clips) (default 3.100)
#   GITHUB_TOKEN      optional, avoids API rate limits when finding the latest release
set -euo pipefail

ARCH="${ARCH:-aarch64}"
PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
QURAN_ALIGN_SPEC="${QURAN_ALIGN_SPEC:-git+https://github.com/moustafacheng/quran-align@main}"
FFMPEG_VERSION="${FFMPEG_VERSION:-7.1.1}"
LAME_VERSION="${LAME_VERSION:-3.100}"
case "$ARCH" in
  aarch64) CLANG_ARCH=arm64 ;;
  x86_64)  CLANG_ARCH=x86_64 ;;
  *) echo "ARCH must be aarch64 or x86_64" >&2; exit 2 ;;
esac

HERE="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$HERE/build/engine"
WORK="$HERE/build/engine-work"
rm -rf "$OUT" "$WORK"
mkdir -p "$OUT/bin" "$OUT/models" "$OUT/LICENSES" "$WORK"

auth=()
if [ -n "${GITHUB_TOKEN:-}" ]; then auth=(-H "Authorization: Bearer $GITHUB_TOKEN"); fi

echo "== Python ($PYTHON_VERSION, $ARCH)"
api="https://api.github.com/repos/astral-sh/python-build-standalone/releases"
if [ -n "${PBS_TAG:-}" ]; then release="$api/tags/$PBS_TAG"; else release="$api/latest"; fi
pattern="cpython-${PYTHON_VERSION//./\\.}\\.[0-9]+(\\+|%2B)[0-9]+-${ARCH}-apple-darwin-install_only\\.tar\\.gz"
url="$(curl -fsSL ${auth[@]+"${auth[@]}"} "$release" \
  | grep -Eo "\"browser_download_url\": *\"[^\"]+\"" | grep -Eo 'https://[^"]+' \
  | grep -E "/$pattern\$" | sort -V | tail -n 1)"
if [ -z "$url" ]; then echo "no python-build-standalone asset matches $pattern" >&2; exit 1; fi
echo "$url"
curl -fsSL "$url" -o "$WORK/python.tar.gz"
tar -xzf "$WORK/python.tar.gz" -C "$OUT"   # makes $OUT/python
PY="$OUT/python/bin/python3"
"$PY" --version

echo "== quran-align ($QURAN_ALIGN_SPEC)"
"$PY" -m pip install --no-cache-dir --disable-pip-version-check --upgrade pip
"$PY" -m pip install --no-cache-dir --disable-pip-version-check "$QURAN_ALIGN_SPEC"
"$PY" -m pip freeze > "$OUT/LICENSES/python-packages.txt"

# The launcher the app runs. -I: ignore the user's PYTHON* variables and site-packages,
# -u: unbuffered, so progress lines reach the app as they happen; -X utf8 for Arabic text.
cat > "$OUT/bin/quran-align" <<'LAUNCHER'
#!/bin/sh
ENGINE="$(cd "$(dirname "$0")/.." && pwd)"
PATH="$ENGINE/bin:$PATH"
export PATH
if [ -z "$QURAN_ALIGN_MODEL_FILE" ]; then
  for model in "$ENGINE"/models/*.onnx; do
    [ -f "$model" ] && QURAN_ALIGN_MODEL_FILE="$model" && export QURAN_ALIGN_MODEL_FILE
    break
  done
fi
exec "$ENGINE/python/bin/python3" -I -u -X utf8 -c 'import sys; from quran_align.cli import main; sys.exit(main())' "$@"
LAUNCHER
chmod +x "$OUT/bin/quran-align"

echo "== ffmpeg $FFMPEG_VERSION and ffprobe, from source"
# A full static ffmpeg is about 64 MB per binary. quran-align and quran-word-align only
# decode common audio to 16 kHz PCM (ffmpeg -ac 1 / -af pan, -ar, -f f32le), read the
# duration (ffprobe) and encode mp3 (libmp3lame, for --cut and clips), so the build keeps
# just that. LGPL: no GPL parts are enabled.
DEPS="$WORK/deps"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
export MACOSX_DEPLOYMENT_TARGET=14.0
FLAGS="-arch $CLANG_ARCH -mmacosx-version-min=14.0 -O2"

curl -fsSL "https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz" -o "$WORK/lame.tar.gz"
tar -xzf "$WORK/lame.tar.gz" -C "$WORK"
(
  cd "$WORK/lame-$LAME_VERSION"
  sed -i '' '/lame_init_old/d' include/libmp3lame.sym   # stale symbol that breaks linking on macOS
  CFLAGS="$FLAGS" LDFLAGS="-arch $CLANG_ARCH" ./configure --prefix="$DEPS" \
    --disable-shared --enable-static --disable-frontend --disable-decoder >/dev/null
  make -j"$JOBS" >/dev/null
  make install >/dev/null
)

curl -fsSL "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" -o "$WORK/ffmpeg.tar.xz"
tar -xJf "$WORK/ffmpeg.tar.xz" -C "$WORK"
(
  cd "$WORK/ffmpeg-$FFMPEG_VERSION"
  ./configure --prefix="$DEPS" --arch="$CLANG_ARCH" --cc=clang \
    --extra-cflags="$FLAGS -I$DEPS/include" --extra-ldflags="-arch $CLANG_ARCH -L$DEPS/lib" \
    --disable-everything --disable-autodetect --disable-network --disable-doc --disable-debug \
    --disable-shared --enable-static --disable-ffplay --enable-ffmpeg --enable-ffprobe \
    --disable-avdevice --disable-swscale --enable-swresample --enable-libmp3lame \
    --enable-protocol=file,pipe \
    --enable-demuxer=mp3,aac,mov,wav,w64,ogg,flac,matroska,caf,aiff \
    --enable-parser=mpegaudio,aac,aac_latm,flac,vorbis,opus \
    --enable-decoder=mp3,mp3float,mp2,mp2float,aac,aac_latm,alac,flac,vorbis,opus,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_f32le,pcm_f64le,pcm_u8 \
    --enable-encoder=libmp3lame,pcm_f32le,pcm_s16le \
    --enable-muxer=mp3,f32le,s16le,wav,null \
    --enable-filter=aresample,aformat,anull,pan,atrim,asetpts,abuffer,abuffersink,null,trim,format >/dev/null
  make -j"$JOBS" >/dev/null
  cp ffmpeg ffprobe "$OUT/bin/"
  cp COPYING.LGPLv2.1 "$OUT/LICENSES/ffmpeg-LGPL-2.1.txt"
)
cp "$WORK/lame-$LAME_VERSION/COPYING" "$OUT/LICENSES/lame-LGPL.txt"
for tool in ffmpeg ffprobe; do
  strip "$OUT/bin/$tool"
  if otool -L "$OUT/bin/$tool" | grep -Eq '/(opt/homebrew|usr/local)/'; then
    echo "$tool links to Homebrew libraries, not a static build" >&2; exit 1
  fi
  "$OUT/bin/$tool" -hide_banner -version | head -n 1
done
"$OUT/bin/ffmpeg" -hide_banner -buildconf > "$OUT/LICENSES/ffmpeg-buildconf.txt" 2>&1 || true

echo "== model"
"$OUT/bin/quran-align" model --download --models-dir "$OUT/models"
ls -l "$OUT/models"

echo "== licences"
cp "$OUT/python/LICENSE.txt" "$OUT/LICENSES/python.txt" 2>/dev/null || true
cat > "$OUT/LICENSES/README.txt" <<NOTE
Bundled with Quran Align Studio:
- CPython $("$PY" -c 'import platform; print(platform.python_version())') from python-build-standalone ($url), PSF licence
- quran-align and its Python dependencies, see python-packages.txt (MIT, BSD, Apache-2.0)
- the Abdou/quran-asr-tiny model (MIT)
- ffmpeg and ffprobe $FFMPEG_VERSION (LGPL 2.1, built from https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz
  with the configuration in ffmpeg-buildconf.txt) and LAME $LAME_VERSION (LGPL), linked statically
NOTE

echo "== trim"
"$PY" -m pip uninstall -y -q pip setuptools wheel 2>/dev/null || true
ORT="$(echo "$OUT"/python/lib/python3*/site-packages/onnxruntime)"
rm -rf "$ORT/transformers" "$ORT/quantization" "$ORT/tools"
rm -rf "$OUT/python/include" "$OUT"/python/lib/python3*/config-* "$OUT"/python/lib/pkgconfig
find "$OUT/python" -type d \( -name __pycache__ -o -name tests -o -name test -o -name idlelib -o -name tkinter \
  -o -name turtledemo -o -name ensurepip \) -prune -exec rm -rf {} +
rm -rf "$OUT/python/lib/tcl"* "$OUT/python/lib/tk"* "$OUT/python/lib/itcl"* "$OUT/python/share" 2>/dev/null || true

echo "== sign (ad-hoc)"
# Apple silicon runs only signed code; ad-hoc is enough to run. A notarized release signs
# these again with a Developer ID and the hardened runtime.
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q 'Mach-O'; then codesign --force --sign - "$f" >/dev/null 2>&1 || echo "could not sign $f"; fi
done < <(find "$OUT" -type f -print0)

echo "== check"
"$OUT/bin/quran-align" --version
"$OUT/bin/quran-align" model
"$OUT/bin/quran-align" formats
rm -rf "$WORK"
du -sh "$OUT"
