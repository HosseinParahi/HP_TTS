#!/bin/bash
# Download what ReadAloud for macOS needs that is not in git, checking every SHA-256.
#   <repo>/models/              Kokoro int8 + voices, Piper (from shared/models.json)
#   <repo>/models/espeak-ng/    espeak-ng-data (espeakng-loader wheel, macos-arm64 entry in shared/models.json)
#   macos/vendor/lib            libespeak-ng.1.dylib (same wheel; GPL-3.0)
#                               libonnxruntime.1.dylib (NuGet Microsoft.ML.OnnxRuntime, osx-arm64)
#   macos/vendor/include        ONNX Runtime C API headers
# Usage: macos/scripts/fetch-deps.sh [--with-fp32]   (fp32 Kokoro is only for the benchmark)
set -euo pipefail
MAC=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$MAC/.." && pwd)
MODELS=$ROOT/models
SHARED=$ROOT/shared/models.json
mkdir -p "$MAC/vendor/lib" "$MAC/vendor/include" "$MODELS"

ORT_VER=1.32.0
ORT_SHA=a9150bc2992cbbb6722070da9910e1ffa989a8bfc67bdd5bb8e745ca755641db
KOKORO_FP32_URL=https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx
KOKORO_FP32_SHA=7d5df8ecf7d4b1878015a32686053fd0eebe2bc377234608764cc0ef3636a6c5

fetch() { # url dest sha256
  local url=$1 dest=$2 sha=$3
  if [[ -f $dest ]] && [[ $(shasum -a 256 "$dest" | cut -d' ' -f1) == "$sha" ]]; then
    echo "ok        $(basename "$dest")"; return
  fi
  echo "download  $(basename "$dest")"
  curl -sSLf -o "$dest.part" "$url"
  local got; got=$(shasum -a 256 "$dest.part" | cut -d' ' -f1)
  if [[ $got != "$sha" ]]; then rm -f "$dest.part"; echo "hash mismatch for $url ($got)" >&2; exit 1; fi
  mv "$dest.part" "$dest"
}

# Models listed in shared/models.json
while read -r name url sha; do
  fetch "$url" "$MODELS/$name" "$sha"
done < <(/usr/bin/python3 -c '
import json,sys
for f in json.load(open(sys.argv[1]))["files"]: print(f["name"], f["url"], f["sha256"])' "$SHARED")
if [[ ${1:-} == --with-fp32 ]]; then fetch $KOKORO_FP32_URL "$MODELS/kokoro-v1.0.onnx" $KOKORO_FP32_SHA; fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# ONNX Runtime (CPU + Core ML execution providers) from the official NuGet package.
if [[ ! -f $MAC/vendor/lib/libonnxruntime.1.dylib || ! -f $MAC/vendor/include/onnxruntime_c_api.h ]]; then
  fetch "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$ORT_VER/microsoft.ml.onnxruntime.$ORT_VER.nupkg" \
        "$TMP/ort.nupkg" $ORT_SHA
  (cd "$TMP" && unzip -oq ort.nupkg 'runtimes/osx-arm64/native/*' 'build/native/include/*')
  # its install name is @rpath/libonnxruntime.1.dylib
  cp "$TMP/runtimes/osx-arm64/native/libonnxruntime.dylib" "$MAC/vendor/lib/libonnxruntime.1.dylib"
  ln -sf libonnxruntime.1.dylib "$MAC/vendor/lib/libonnxruntime.dylib"
  cp "$TMP"/build/native/include/*.h "$MAC/vendor/include/"
  echo "installed onnxruntime $ORT_VER"
else echo "ok        onnxruntime"; fi

# espeak-ng 1.52: the same build kokoro-onnx uses in Python (espeakng-loader), so phonemes match.
if [[ ! -f $MAC/vendor/lib/libespeak-ng.1.dylib || ! -d $MODELS/espeak-ng/espeak-ng-data ]]; then
  read -r VER FILE SHA < <(/usr/bin/python3 -c '
import json,sys
e=json.load(open(sys.argv[1]))["espeak_ng"]; w=e["wheels"]["macos-arm64"]
print(e["version"], w["file"], w["sha256"])' "$SHARED")
  URL=$(curl -sSLf "https://pypi.org/pypi/espeakng-loader/$VER/json" | /usr/bin/python3 -c '
import json,sys
f=sys.argv[1]; print([u["url"] for u in json.load(sys.stdin)["urls"] if u["filename"]==f][0])' "$FILE")
  fetch "$URL" "$TMP/espeak.whl" "$SHA"
  (cd "$TMP" && unzip -oq espeak.whl -d x)
  # its install name is @rpath/libespeak-ng.1.dylib
  cp "$TMP/x/espeakng_loader/libespeak-ng.1.dylib" "$MAC/vendor/lib/"
  ln -sf libespeak-ng.1.dylib "$MAC/vendor/lib/libespeak-ng.dylib"
  rm -rf "$MODELS/espeak-ng/espeak-ng-data"
  mkdir -p "$MODELS/espeak-ng"
  cp -R "$TMP/x/espeakng_loader/espeak-ng-data" "$MODELS/espeak-ng/"
  echo "installed espeak-ng (espeakng-loader $VER)"
else echo "ok        espeak-ng"; fi

echo "done: $MODELS and $MAC/vendor"
