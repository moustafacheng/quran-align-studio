#!/bin/bash
# Builds the engine that ships inside Quran Align Studio.app, into macos/build/engine:
#
#   engine/python/          relocatable CPython (python-build-standalone) with quran-align installed
#   engine/bin/quran-align  launcher the app runs
#   engine/bin/ffmpeg, ffprobe   static builds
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
#   FFMPEG_URL, FFPROBE_URL   zip files with a static ffmpeg / ffprobe for ARCH
#   GITHUB_TOKEN      optional, avoids API rate limits when finding the latest release
set -euo pipefail

ARCH="${ARCH:-aarch64}"
PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
QURAN_ALIGN_SPEC="${QURAN_ALIGN_SPEC:-git+https://github.com/moustafacheng/quran-align@main}"
case "$ARCH" in
  aarch64) FF_ARCH=arm64 ;;
  x86_64)  FF_ARCH=amd64 ;;
  *) echo "ARCH must be aarch64 or x86_64" >&2; exit 2 ;;
esac
FFMPEG_URL="${FFMPEG_URL:-https://ffmpeg.martin-riedl.de/redirect/latest/macos/$FF_ARCH/release/ffmpeg.zip}"
FFPROBE_URL="${FFPROBE_URL:-https://ffmpeg.martin-riedl.de/redirect/latest/macos/$FF_ARCH/release/ffprobe.zip}"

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

echo "== ffmpeg and ffprobe"
for tool in ffmpeg ffprobe; do
  if [ "$tool" = ffmpeg ]; then u="$FFMPEG_URL"; else u="$FFPROBE_URL"; fi
  echo "$u"
  curl -fsSL "$u" -o "$WORK/$tool.zip"
  mkdir -p "$WORK/$tool"
  unzip -oq "$WORK/$tool.zip" -d "$WORK/$tool"
  found="$(find "$WORK/$tool" -type f -name "$tool" | head -n 1)"
  if [ -z "$found" ]; then echo "no $tool in $u" >&2; exit 1; fi
  cp "$found" "$OUT/bin/$tool"
  chmod +x "$OUT/bin/$tool"
  # A static build must not need Homebrew's libraries.
  if otool -L "$OUT/bin/$tool" | grep -Eq '/(opt/homebrew|usr/local)/'; then
    echo "$tool links to Homebrew libraries, not a static build" >&2; exit 1
  fi
  "$OUT/bin/$tool" -hide_banner -version | head -n 1
done
"$OUT/bin/ffmpeg" -hide_banner -L > "$OUT/LICENSES/ffmpeg.txt" 2>&1 || true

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
- static ffmpeg and ffprobe from $FFMPEG_URL; their licence and configuration are in ffmpeg.txt
  (source code: https://ffmpeg.org/download.html)
NOTE

echo "== trim"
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
