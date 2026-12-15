#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../NetworkHelper"
: "${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME to the Android NDK root}"
: "${OMUX_NETWORK_LIBS:?Set OMUX_NETWORK_LIBS to an absolute output directory}"
[[ "$OMUX_NETWORK_LIBS" = /* ]] || exit 2
tools=("$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin)
export GOOS=android GOARCH=arm64 CGO_ENABLED=1 CC="${tools[0]}/aarch64-linux-android26-clang"
mkdir -p "$OMUX_NETWORK_LIBS/arm64-v8a"
go build -mod=readonly -trimpath -ldflags '-s -w' -o "$OMUX_NETWORK_LIBS/arm64-v8a/libomuxnet.so" .
