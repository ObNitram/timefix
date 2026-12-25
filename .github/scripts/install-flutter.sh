#!/usr/bin/env bash
# Installs the pinned Flutter SDK from Google's official storage, without a
# third-party action. Usage: install-flutter.sh <version> <directory>
set -euo pipefail
version="$1"
dir="$2"
if [ ! -x "$dir/flutter/bin/flutter" ]; then
  mkdir -p "$dir"
  base="https://storage.googleapis.com/flutter_infra_release/releases/stable"
  if [ "$(uname -s)" = "Darwin" ]; then
    arch=""
    [ "$(uname -m)" = "arm64" ] && arch="arm64_"
    curl -fsSL --retry 3 -o "$RUNNER_TEMP/flutter.zip" "$base/macos/flutter_macos_${arch}${version}-stable.zip"
    unzip -q "$RUNNER_TEMP/flutter.zip" -d "$dir"
  else
    curl -fsSL --retry 3 "$base/linux/flutter_linux_${version}-stable.tar.xz" | tar -xJ -C "$dir"
  fi
fi
git config --global --add safe.directory "$dir/flutter"
echo "$dir/flutter/bin" >> "$GITHUB_PATH"
"$dir/flutter/bin/flutter" --disable-analytics >/dev/null
"$dir/flutter/bin/flutter" --version
