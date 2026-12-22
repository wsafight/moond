#!/usr/bin/env sh
set -eu

REPO="wsafight/moond"
INSTALL_DIR="${MOOND_INSTALL_DIR:-/usr/local/bin}"
VERSION="${MOOND_VERSION:-latest}"

OS=$(uname -s)
ARCH=$(uname -m)

case "$OS" in
  Darwin) OS_TAG="darwin" ;;
  Linux)  OS_TAG="linux" ;;
  *)
    echo "error: unsupported OS: $OS" >&2
    exit 1
    ;;
esac

case "$ARCH" in
  arm64|aarch64) ARCH_TAG="arm64" ;;
  x86_64|amd64)  ARCH_TAG="x86_64" ;;
  *)
    echo "error: unsupported architecture: $ARCH" >&2
    exit 1
    ;;
esac

if [ "$OS_TAG" = "darwin" ] && [ "$ARCH_TAG" = "x86_64" ]; then
  cat >&2 <<'EOF'
error: there is no prebuilt moond release for macOS on Intel (x86_64).

Build from source with MoonBit:

  git clone https://github.com/wsafight/moond.git
  cd moond
  moon build --target native --release
  sudo install -m 0755 \
    _build/native/release/build/main/main.exe \
    /usr/local/bin/moond

Install MoonBit first if needed: https://www.moonbitlang.com/download
EOF
  exit 1
fi

TARGET="${OS_TAG}-${ARCH_TAG}"
ASSET="moond-${TARGET}.tar.gz"

if [ "$VERSION" = "latest" ]; then
  BASE_URL="https://github.com/${REPO}/releases/latest/download"
else
  case "$VERSION" in
    v*) TAG="$VERSION" ;;
    *) TAG="v$VERSION" ;;
  esac
  BASE_URL="https://github.com/${REPO}/releases/download/${TAG}"
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Downloading ${ASSET} from ${BASE_URL}..."
curl -fsSL "${BASE_URL}/${ASSET}" -o "${TMP_DIR}/${ASSET}"

warn_checksum_skipped() {
  cat >&2 <<'EOF'
************************************************************
WARNING: checksum metadata for this release is unavailable.
MOOND_SKIP_CHECKSUM=1 is set, so installation will continue
WITHOUT verifying the downloaded binary's SHA256 checksum.
Only use this override if you understand the supply-chain risk.
************************************************************
EOF
}

VERIFY_CHECKSUM=0
if curl -fsSL "${BASE_URL}/SHA256SUMS.txt" -o "${TMP_DIR}/SHA256SUMS.txt"; then
  EXPECTED=$(awk -v f="${ASSET}" '$NF == f {print $1}' "${TMP_DIR}/SHA256SUMS.txt")
  if [ -z "$EXPECTED" ]; then
    if [ "${MOOND_SKIP_CHECKSUM:-0}" = "1" ]; then
      warn_checksum_skipped
    else
      echo "error: SHA256SUMS.txt has no entry for ${ASSET}" >&2
      echo "Refusing to install without checksum verification." >&2
      echo "Set MOOND_SKIP_CHECKSUM=1 to bypass this requirement (not recommended)." >&2
      exit 1
    fi
  else
    VERIFY_CHECKSUM=1
  fi
elif [ "${MOOND_SKIP_CHECKSUM:-0}" = "1" ]; then
  warn_checksum_skipped
else
  echo "error: failed to download SHA256SUMS.txt for ${VERSION}" >&2
  echo "Refusing to install without checksum verification." >&2
  echo "Set MOOND_SKIP_CHECKSUM=1 to bypass this requirement (not recommended)." >&2
  exit 1
fi

if [ "$VERIFY_CHECKSUM" -eq 1 ]; then
  if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL=$(sha256sum "${TMP_DIR}/${ASSET}" | awk '{print $1}')
  else
    ACTUAL=$(shasum -a 256 "${TMP_DIR}/${ASSET}" | awk '{print $1}')
  fi
  if [ "$EXPECTED" != "$ACTUAL" ]; then
    echo "error: checksum mismatch for ${ASSET}" >&2
    exit 1
  fi
  echo "Checksum verified."
fi

tar -xzf "${TMP_DIR}/${ASSET}" -C "${TMP_DIR}"
if [ ! -d "${INSTALL_DIR}" ]; then
  if ! mkdir -p "${INSTALL_DIR}" 2>/dev/null; then
    if [ "$(id -u)" -eq 0 ]; then
      # Re-run without suppressing the error and let set -e abort installation.
      mkdir -p "${INSTALL_DIR}"
    else
      sudo mkdir -p "${INSTALL_DIR}"
    fi
  fi
fi
if [ -w "${INSTALL_DIR}" ]; then
  install -m 0755 "${TMP_DIR}/moond-${TARGET}" "${INSTALL_DIR}/moond"
else
  sudo install -m 0755 "${TMP_DIR}/moond-${TARGET}" "${INSTALL_DIR}/moond"
fi

echo "Installed moond to ${INSTALL_DIR}/moond"
"${INSTALL_DIR}/moond" version || true
