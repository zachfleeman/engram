#!/usr/bin/env bash
# Install a prebuilt Linux release of Engram directly from GitHub Releases with
# SHA-256 verification (no Swift toolchain required).
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/zachfleeman/engram/main/Scripts/install-linux-release.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/zachfleeman/engram/main/Scripts/install-linux-release.sh | bash -s -- --version 0.1.3
#   curl -fsSL https://raw.githubusercontent.com/zachfleeman/engram/main/Scripts/install-linux-release.sh | bash -s -- --system
#
# Options:
#   --version <x.y.z>               Specific release version (defaults to latest GitHub release)
#   --distro <arch|ubuntu|fedora>   Override distro auto-detection
#   --prefix <dir>                  Install prefix for tarball mode (default: ~/.local)
#   --system                        Download and install the native system package (.pkg.tar.zst / .deb / .rpm) via sudo
set -euo pipefail

REPO="${ENGRAM_REPO:-zachfleeman/engram}"
VERSION="${ENGRAM_VERSION:-}"
DISTRO=""
PREFIX="${PREFIX:-${HOME}/.local}"
SYSTEM_MODE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --distro) DISTRO="$2"; shift 2 ;;
        --prefix) PREFIX="$2"; shift 2 ;;
        --system) SYSTEM_MODE=1; shift ;;
        *) echo "error: unknown option '$1'" >&2; exit 1 ;;
    esac
done

ARCH="$(uname -m)"
case "${ARCH}" in
    x86_64) DEB_ARCH="amd64" ;;
    aarch64|arm64) ARCH="aarch64"; DEB_ARCH="arm64" ;;
    *) echo "error: unsupported architecture '${ARCH}'" >&2; exit 1 ;;
esac

if [ -z "${DISTRO}" ]; then
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        case "${ID:-}:${ID_LIKE:-}" in
            *arch*|*omarchy*|*endeavouros*|*cachyos*|*manjaro*) DISTRO="arch" ;;
            *ubuntu*|*debian*|*pop*|*mint*) DISTRO="ubuntu" ;;
            *fedora*|*rhel*|*centos*) DISTRO="fedora" ;;
            *)
                echo "error: could not auto-detect distro from /etc/os-release; pass --distro arch|ubuntu|fedora" >&2
                exit 1
                ;;
        esac
    else
        echo "error: /etc/os-release not found; pass --distro arch|ubuntu|fedora" >&2
        exit 1
    fi
fi

if [ -z "${VERSION}" ]; then
    echo "==> Checking latest Engram release on GitHub (${REPO})..."
    TAG="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" \
        | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    [ -n "${TAG}" ] || { echo "error: failed to resolve latest release tag from GitHub" >&2; exit 1; }
    VERSION="${TAG#v}"
else
    VERSION="${VERSION#v}"
    TAG="v${VERSION}"
fi

BASE_URL="https://github.com/${REPO}/releases/download/${TAG}"
if [ "${SYSTEM_MODE}" -eq 1 ]; then
    case "${DISTRO}" in
        arch) ASSET="engram-bin-${VERSION}-1-${ARCH}.pkg.tar.zst" ;;
        ubuntu) ASSET="engram_${VERSION}_${DEB_ARCH}.deb" ;;
        fedora) ASSET="engram-${VERSION}-1.${ARCH}.rpm" ;;
        *) echo "error: --system is only supported on arch, ubuntu, and fedora" >&2; exit 1 ;;
    esac
else
    ASSET="engram-${VERSION}-linux-${DISTRO}-${ARCH}.tar.gz"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "==> Downloading ${ASSET} (${TAG})..."
curl -fL --progress-bar "${BASE_URL}/${ASSET}" -o "${TMP_DIR}/${ASSET}"
echo "==> Downloading and verifying SHA256SUMS-linux.txt..."
curl -fsSL "${BASE_URL}/SHA256SUMS-linux.txt" -o "${TMP_DIR}/SHA256SUMS-linux.txt"

EXPECTED_LINE="$(grep -E "[[:space:]]${ASSET}\$" "${TMP_DIR}/SHA256SUMS-linux.txt" || true)"
if [ -z "${EXPECTED_LINE}" ]; then
    echo "error: ${ASSET} not found in SHA256SUMS-linux.txt — aborting install" >&2
    exit 1
fi
(cd "${TMP_DIR}" && printf '%s\n' "${EXPECTED_LINE}" | sha256sum --check --strict -)

if [ "${SYSTEM_MODE}" -eq 1 ]; then
    case "${DISTRO}" in
        arch)
            sudo pacman -U --needed "${TMP_DIR}/${ASSET}"
            ;;
        ubuntu)
            sudo apt-get update
            sudo apt-get install -y "${TMP_DIR}/${ASSET}"
            ;;
        fedora)
            sudo dnf install -y "${TMP_DIR}/${ASSET}"
            ;;
    esac
else
    tar -C "${TMP_DIR}" -xzf "${TMP_DIR}/${ASSET}"
    PREFIX="${PREFIX}" "${TMP_DIR}/engram-${VERSION}/install.sh"
fi
