#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Compile only. No signing, installation, profile reads or VPN activation.
set -euo pipefail
cd "$(dirname "$0")"
out="${1:?absolute build directory}"
[[ "$out" == /* ]]
mkdir -p "$out"
export MACOSX_DEPLOYMENT_TARGET=14.0
(
  cd Engine
  go mod download
  go mod verify
  go test -race -timeout 60s ./...
  go vet ./...
  CGO_ENABLED=1 GOARCH=arm64 go build -mod=readonly -trimpath -buildvcs=false -tags appvpn \
    -buildmode=c-archive -o "$out/Engine.a" .
)
swiftc -swift-version 5 -O -target arm64-apple-macos14 -import-objc-header "$out/Engine.h" \
  Provider/main.swift "$out/Engine.a" -framework Security -framework NetworkExtension \
  -framework SystemConfiguration -framework CoreFoundation -lresolv -o "$out/AppVPN"
swiftc -D APP_VPN -typecheck -target arm64-apple-macos14 ../Mac/*.swift
