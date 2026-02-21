#!/usr/bin/env bash
# VisionOCR install script
# Builds the release binary and installs it to /usr/local/bin

set -euo pipefail

INSTALL_DIR="${1:-/usr/local/bin}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"

echo "Building VisionOCR..."
cd "$REPO_ROOT"
swift build -c release 2>&1

BINARY="$REPO_ROOT/.build/release/ocr"

if [ ! -f "$BINARY" ]; then
    echo "error: build succeeded but binary not found at $BINARY" >&2
    exit 1
fi

echo "Installing ocr to $INSTALL_DIR ..."
install -d "$INSTALL_DIR"
install -m 0755 "$BINARY" "$INSTALL_DIR/ocr"

echo "ocr $($INSTALL_DIR/ocr --version) installed successfully."
echo ""
echo "Run 'ocr --help' to get started."
