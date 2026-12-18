#!/bin/sh
# Install leash-bridge from GitHub Releases (macOS / Linux).
# Usage:
#   curl -fsSL https://github.com/<owner>/<repo>/releases/latest/download/install-bridge.sh | sh
# Environment overrides:
#   LEASH_REPO         GitHub repo slug (owner/repo), pre-filled in release copies
#   LEASH_VERSION      Release tag (e.g. v0.2.0); defaults to latest
#   LEASH_INSTALL_DIR  Destination directory (defaults to ~/.local/bin)
set -eu

DEFAULT_REPO=""
REPO="${LEASH_REPO:-$DEFAULT_REPO}"
VERSION="${LEASH_VERSION:-latest}"
INSTALL_DIR="${LEASH_INSTALL_DIR:-$HOME/.local/bin}"

if [ -z "$REPO" ]; then
  echo "error: LEASH_REPO is not set (example: LEASH_REPO=owner/Leash sh install-bridge.sh)" >&2
  echo "       or download install-bridge.sh directly from the GitHub Releases page." >&2
  exit 1
fi

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "error: required command not found: $1" >&2
    exit 1
  }
}

need curl
need tar

OS="$(uname -s)"
ARCH="$(uname -m)"

case "$OS" in
  Darwin) OS_KEY="macos" ;;
  Linux)  OS_KEY="linux" ;;
  *)
    echo "error: unsupported OS: $OS (use install-bridge.ps1 on Windows)" >&2
    exit 1
    ;;
esac

case "$ARCH" in
  arm64|aarch64) ARCH_KEY="arm64" ;;
  x86_64|amd64)  ARCH_KEY="x86_64" ;;
  *)
    echo "error: unsupported architecture: $ARCH" >&2
    exit 1
    ;;
esac

if [ "$OS_KEY" = "macos" ] && [ "$ARCH_KEY" != "arm64" ]; then
  echo "error: macOS $ARCH is not supported (Apple Silicon arm64 required)" >&2
  exit 1
fi

ASSET="leash-bridge-${OS_KEY}-${ARCH_KEY}.tar.gz"
if [ "$VERSION" = "latest" ]; then
  BASE_URL="https://github.com/${REPO}/releases/latest/download"
else
  BASE_URL="https://github.com/${REPO}/releases/download/${VERSION}"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Downloading ${ASSET} from ${REPO} (${VERSION})..."
curl -fL --retry 3 --proto '=https' --tlsv1.2 "${BASE_URL}/${ASSET}" -o "${TMP_DIR}/${ASSET}"

if curl -fsSL --proto '=https' --tlsv1.2 "${BASE_URL}/SHA256SUMS.txt" -o "${TMP_DIR}/SHA256SUMS.txt" 2>/dev/null; then
  EXPECTED="$(awk -v f="$ASSET" '$2 == f || $2 == ("*" f) { print $1; exit }' "${TMP_DIR}/SHA256SUMS.txt")"
  if [ -n "$EXPECTED" ]; then
    if command -v shasum >/dev/null 2>&1; then
      ACTUAL="$(shasum -a 256 "${TMP_DIR}/${ASSET}" | awk '{ print $1 }')"
    elif command -v sha256sum >/dev/null 2>&1; then
      ACTUAL="$(sha256sum "${TMP_DIR}/${ASSET}" | awk '{ print $1 }')"
    else
      ACTUAL=""
    fi
    if [ -n "$ACTUAL" ] && [ "$ACTUAL" != "$EXPECTED" ]; then
      echo "error: SHA-256 mismatch for ${ASSET}" >&2
      echo "  expected: ${EXPECTED}" >&2
      echo "  actual:   ${ACTUAL}" >&2
      exit 1
    fi
    [ -n "$ACTUAL" ] && echo "Verified SHA-256 checksum."
  fi
fi

tar -xzf "${TMP_DIR}/${ASSET}" -C "$TMP_DIR"
mkdir -p "$INSTALL_DIR"
install -m 0755 "${TMP_DIR}/leash-bridge" "${INSTALL_DIR}/leash-bridge"

echo ""
echo "Installed $("${INSTALL_DIR}/leash-bridge" --version 2>/dev/null || echo leash-bridge) to ${INSTALL_DIR}/leash-bridge"

case ":${PATH}:" in
  *":${INSTALL_DIR}:"*) ;;
  *)
    echo ""
    echo "Add ${INSTALL_DIR} to your PATH to run leash-bridge from anywhere:"
    echo "  export PATH=\"${INSTALL_DIR}:\$PATH\""
    ;;
esac

echo ""
echo "Next steps:"
echo "  leash-bridge doctor   # check agents and network"
echo "  leash-bridge          # start the bridge and print pairing details"
