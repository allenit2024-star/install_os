#!/usr/bin/env zsh
set -euo pipefail

WIN_DIR="$(cd "$(dirname "$0")" && pwd)"
GO_BIN="/tmp/go_toolchain/go/bin/go"
if ! [ -x "$GO_BIN" ]; then
  GO_BIN="$(which go)"
fi

cd "$WIN_DIR"
mkdir -p build

echo "==> 1. Running Windows Go unit tests..."
"$GO_BIN" test -v ./...

echo "==> 2. Generating Windows PE .syso icon resources (amd64 & arm64)..."
python3 "$WIN_DIR/gen_syso.py" "$WIN_DIR/assets/app.ico" amd64 "$WIN_DIR/resource_windows_amd64.syso"
python3 "$WIN_DIR/gen_syso.py" "$WIN_DIR/assets/app.ico" arm64 "$WIN_DIR/resource_windows_arm64.syso"

echo "==> 3. Cross-compiling ALlenit_windows安装器_x64.exe (Windows 7/8.1/10/11 x64)..."
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 "$GO_BIN" build \
  -trimpath \
  -ldflags="-s -w -H=windowsgui" \
  -o "$WIN_DIR/build/ALlenit_windows安装器_x64.exe" .

echo "==> 4. Cross-compiling ALlenit_windows安装器_arm64.exe (Windows 10/11 ARM64)..."
CGO_ENABLED=0 GOOS=windows GOARCH=arm64 "$GO_BIN" build \
  -trimpath \
  -ldflags="-s -w -H=windowsgui" \
  -o "$WIN_DIR/build/ALlenit_windows安装器_arm64.exe" .

echo "==> 5. Verifying generated PE32+ executables..."
file "$WIN_DIR/build/ALlenit_windows安装器_x64.exe"
file "$WIN_DIR/build/ALlenit_windows安装器_arm64.exe"
ls -lh "$WIN_DIR/build/"
