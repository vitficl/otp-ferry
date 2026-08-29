#!/bin/bash
# Verify the decoder, code generator, exporters and matcher against known-good vectors.
set -euo pipefail
cd "$(dirname "$0")"
SDK="$(xcrun --show-sdk-path)"
mkdir -p build

# Regenerate the fixture from Tools/makefixture.swift when asked, or if it is missing.
if [ "${1:-}" = "--regenerate-fixture" ] || [ ! -f Tests/fixtures/migration_export.txt ]; then
  swiftc -parse-as-library -swift-version 5 -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -framework AppKit -framework CryptoKit \
    -o build/makefixture Sources/Core.swift Tools/makefixture.swift
  ./build/makefixture Tests/fixtures/migration_export.txt
  shift || true
fi
swiftc -swift-version 5 -O -sdk "$SDK" -target arm64-apple-macosx14.0 \
  -framework AppKit -framework Vision -framework CoreImage -framework CryptoKit \
  -o build/otpferry-tests \
  Sources/Core.swift Sources/QRCode.swift Sources/Exporters.swift Sources/BitwardenCLI.swift \
  Tests/main.swift
exec ./build/otpferry-tests "Tests/fixtures/migration_export.txt"
