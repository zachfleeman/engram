#!/usr/bin/env bash
# Package self-contained Linux release artifacts for Engram (bundled Swift runtime,
# system-linked GTK4 / Libadwaita / WebKitGTK 6.0 / SQLite / OpenSSL / libsecret).
#
# Usage:
#   ./Scripts/package-linux.sh <version> [options]
#
# Options:
#   --distro <arch|ubuntu|fedora>   Distro label for tarball naming (auto-detected if omitted)
#   --formats <tar,arch,deb,rpm>    Comma-separated output formats (default: tar)
#   --repo <owner/repo>             GitHub repo for PKGBUILD/spec metadata (default: zachfleeman/engram)
#   --skip-build                    Reuse existing `.build/.../release` binaries
#
# Outputs written to dist/:
#   dist/engram-<version>-linux-<distro>-<arch>.tar.gz   (portable tarball + install.sh)
#   dist/engram-<version>-1-<arch>.pkg.tar.zst           (Arch / Omarchy native package)
#   dist/PKGBUILD & dist/engram.install                  (AUR-ready PKGBUILD pointing at GitHub Release)
#   dist/engram_<version>_<deb_arch>.deb                 (Debian / Ubuntu native package)
#   dist/engram-<version>-1.<arch>.rpm                   (Fedora native package)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if [ $# -lt 1 ]; then
    echo "usage: $0 <version, e.g. 0.1.3> [--distro arch|ubuntu|fedora] [--formats tar,arch,deb,rpm] [--skip-build]" >&2
    exit 1
fi

VERSION="$1"
shift
VERSION="${VERSION#v}"
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9]+)*$ ]] || {
    echo "error: invalid version '${VERSION}' (expected e.g. 0.1.3)" >&2
    exit 1
}

DISTRO=""
FORMATS="tar"
REPO="${ENGRAM_REPO:-zachfleeman/engram}"
SKIP_BUILD=0

while [ $# -gt 0 ]; do
    case "$1" in
        --distro) DISTRO="$2"; shift 2 ;;
        --formats) FORMATS="$2"; shift 2 ;;
        --repo) REPO="$2"; shift 2 ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        *) echo "error: unknown argument '$1'" >&2; exit 1 ;;
    esac
done

ARCH="$(uname -m)"
case "${ARCH}" in
    x86_64) DEB_ARCH="amd64" ;;
    aarch64|arm64) ARCH="aarch64"; DEB_ARCH="arm64" ;;
    *) DEB_ARCH="${ARCH}" ;;
esac

if [ -z "${DISTRO}" ]; then
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        case "${ID:-}:${ID_LIKE:-}" in
            *arch*|*omarchy*|*endeavouros*|*cachyos*|*manjaro*) DISTRO="arch" ;;
            *ubuntu*|*debian*|*pop*|*mint*) DISTRO="ubuntu" ;;
            *fedora*|*rhel*|*centos*) DISTRO="fedora" ;;
            *) DISTRO="generic" ;;
        esac
    else
        DISTRO="generic"
    fi
fi

# Include user-local Swift toolchain paths if present
if [ -f "${HOME}/.local/share/swiftly/env.sh" ]; then
    # shellcheck disable=SC1091
    . "${HOME}/.local/share/swiftly/env.sh"
fi
for p in "${HOME}/.local/bin" "${HOME}/.local/share/swiftly/bin" "${HOME}/.local/share/swift/usr/bin"; do
    if [ -d "${p}" ]; then
        export PATH="${p}:${PATH}"
    fi
done

SWIFTC_BIN="$(command -v swiftc || true)"
if [ -z "${SWIFTC_BIN}" ]; then
    echo "error: swiftc not found in PATH" >&2
    exit 1
fi

# Resolve actual Swift toolchain root (handles swiftly shims and direct installs)
SWIFT_LIB_DIR=""
if command -v swiftly >/dev/null 2>&1; then
    TC_LOC="$(swiftly use --print-location 2>/dev/null || true)"
    if [ -n "${TC_LOC}" ] && [ -d "${TC_LOC}/usr/lib/swift/linux" ]; then
        SWIFT_LIB_DIR="${TC_LOC}/usr/lib/swift/linux"
    fi
fi
if [ -z "${SWIFT_LIB_DIR}" ] && [ -d "${HOME}/.local/share/swift/usr/lib/swift/linux" ]; then
    SWIFT_LIB_DIR="${HOME}/.local/share/swift/usr/lib/swift/linux"
fi
if [ -z "${SWIFT_LIB_DIR}" ]; then
    SWIFTC_REAL="$(readlink -f "${SWIFTC_BIN}")"
    CANDIDATE="$(cd "$(dirname "${SWIFTC_REAL}")/.." && pwd)/lib/swift/linux"
    if [ -d "${CANDIDATE}" ]; then
        SWIFT_LIB_DIR="${CANDIDATE}"
    fi
fi

if [ -z "${SWIFT_LIB_DIR}" ] || [ ! -d "${SWIFT_LIB_DIR}" ]; then
    echo "error: could not locate Swift Linux runtime library directory (lib/swift/linux)" >&2
    exit 1
fi
SWIFT_TOOLCHAIN_ROOT="$(cd "${SWIFT_LIB_DIR}/../../.." && pwd)"
echo "==> Packaging Engram ${VERSION} (${DISTRO}/${ARCH}) using Swift runtime at ${SWIFT_LIB_DIR}"

if [ "${SKIP_BUILD}" -eq 0 ]; then
    echo "==> Building release binaries..."
    swift build -c release
fi

OUT_DIR="$(swift build -c release --show-bin-path)"
[ -x "${OUT_DIR}/engram" ] || { echo "error: missing ${OUT_DIR}/engram" >&2; exit 1; }
[ -x "${OUT_DIR}/engram-cli" ] || { echo "error: missing ${OUT_DIR}/engram-cli" >&2; exit 1; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

STAGE_DIR="${WORK_DIR}/engram-${VERSION}"
mkdir -p \
    "${STAGE_DIR}/bin" \
    "${STAGE_DIR}/libexec/engram" \
    "${STAGE_DIR}/lib/engram" \
    "${STAGE_DIR}/lib/systemd/user" \
    "${STAGE_DIR}/share/applications" \
    "${STAGE_DIR}/share/icons/hicolor/512x512/apps"

install -m 755 "${OUT_DIR}/engram" "${STAGE_DIR}/libexec/engram/engram-bin"
install -m 755 "${OUT_DIR}/engram-cli" "${STAGE_DIR}/libexec/engram/engram-cli-bin"

# Strip build-host RUNPATH baked in by SwiftPM (satisfies Fedora check-rpaths and avoids leaking build paths)
if command -v patchelf >/dev/null 2>&1; then
    patchelf --remove-rpath "${STAGE_DIR}/libexec/engram/engram-bin"
    patchelf --remove-rpath "${STAGE_DIR}/libexec/engram/engram-cli-bin"
fi

# Relocatable launcher wrappers — resolve PREFIX relative to script path so the same
# binaries work cleanly from /usr, /usr/local, ~/.local, or an unpacked tarball.
cat > "${STAGE_DIR}/bin/engram" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
SELF="$(readlink -f "$0")"
PREFIX="$(cd "$(dirname "$SELF")/.." && pwd)"
export LD_LIBRARY_PATH="${PREFIX}/lib/engram${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
exec "${PREFIX}/libexec/engram/engram-bin" "$@"
EOF
chmod 755 "${STAGE_DIR}/bin/engram"

cat > "${STAGE_DIR}/bin/engram-cli" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
SELF="$(readlink -f "$0")"
PREFIX="$(cd "$(dirname "$SELF")/.." && pwd)"
export LD_LIBRARY_PATH="${PREFIX}/lib/engram${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
exec "${PREFIX}/libexec/engram/engram-cli-bin" "$@"
EOF
chmod 755 "${STAGE_DIR}/bin/engram-cli"

# Bundle ONLY Swift runtime shared libraries resolved from the Swift toolchain directory.
# System libraries (GTK4, Libadwaita, WebKitGTK 6.0, SQLite, OpenSSL, zlib, libsecret) stay system-linked.
echo "==> Bundling Swift runtime libraries..."
BUNDLED_COUNT=0
while IFS= read -r lib_path; do
    [ -n "${lib_path}" ] || continue
    [ -e "${lib_path}" ] || continue
    base_name="$(basename "${lib_path}")"
    if [ ! -e "${STAGE_DIR}/lib/engram/${base_name}" ]; then
        cp -L "${lib_path}" "${STAGE_DIR}/lib/engram/${base_name}"
        chmod 644 "${STAGE_DIR}/lib/engram/${base_name}"
        BUNDLED_COUNT=$((BUNDLED_COUNT + 1))
    fi
done < <(
    LD_LIBRARY_PATH="${SWIFT_LIB_DIR}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
        ldd "${STAGE_DIR}/libexec/engram/engram-bin" "${STAGE_DIR}/libexec/engram/engram-cli-bin" \
        | awk '/=>/ { print $3 }' \
        | grep -F "${SWIFT_TOOLCHAIN_ROOT}" \
        | sort -u
)
echo "    Bundled ${BUNDLED_COUNT} Swift runtime libraries."

# Verify zero unresolved libraries when running solely against our bundled lib/engram (no Swift in PATH/LD_LIBRARY_PATH)
echo "==> Verifying bundled dynamic linkage..."
MISSING_LIBS="$(
    env -i PATH=/usr/bin:/bin LD_LIBRARY_PATH="${STAGE_DIR}/lib/engram" \
        ldd "${STAGE_DIR}/libexec/engram/engram-bin" "${STAGE_DIR}/libexec/engram/engram-cli-bin" \
        | grep "not found" || true
)"
if [ -n "${MISSING_LIBS}" ]; then
    echo "error: unresolved shared libraries in packaged binaries:" >&2
    echo "${MISSING_LIBS}" >&2
    exit 1
fi

# Smoke-test engram-cli in a completely stripped environment (zero Swift toolchain env vars)
CLI_VER="$(env -i HOME="${WORK_DIR}" PATH=/usr/bin:/bin "${STAGE_DIR}/bin/engram-cli" --version)"
echo "    Smoke test OK: ${CLI_VER}"

# Desktop entry, icon, and systemd --user templates
install -m 644 "${ROOT_DIR}/packaging/linux/com.zfleeman.engram.desktop" \
    "${STAGE_DIR}/share/applications/com.zfleeman.engram.desktop"
if [ -f "${ROOT_DIR}/Resources/IconMaster.png" ]; then
    install -m 644 "${ROOT_DIR}/Resources/IconMaster.png" \
        "${STAGE_DIR}/share/icons/hicolor/512x512/apps/engram.png"
fi
install -m 644 "${ROOT_DIR}/packaging/linux/engram-sync.service" \
    "${STAGE_DIR}/lib/systemd/user/engram-sync.service"
install -m 644 "${ROOT_DIR}/packaging/linux/engram-sync.timer" \
    "${STAGE_DIR}/lib/systemd/user/engram-sync.timer"

# Self-contained tarball installer & uninstaller
cat > "${STAGE_DIR}/install.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="${PREFIX:-${HOME}/.local}"

mkdir -p \
    "${PREFIX}/bin" \
    "${PREFIX}/libexec/engram" \
    "${PREFIX}/lib/engram" \
    "${PREFIX}/share/applications" \
    "${PREFIX}/share/icons/hicolor/512x512/apps"

rm -rf "${PREFIX}/lib/engram"
mkdir -p "${PREFIX}/lib/engram"

install -m 755 "${SRC_DIR}/bin/engram" "${PREFIX}/bin/engram"
install -m 755 "${SRC_DIR}/bin/engram-cli" "${PREFIX}/bin/engram-cli"
install -m 755 "${SRC_DIR}/libexec/engram/engram-bin" "${PREFIX}/libexec/engram/engram-bin"
install -m 755 "${SRC_DIR}/libexec/engram/engram-cli-bin" "${PREFIX}/libexec/engram/engram-cli-bin"
cp -a "${SRC_DIR}/lib/engram/." "${PREFIX}/lib/engram/"

sed "s|^Exec=engram |Exec=${PREFIX}/bin/engram |" \
    "${SRC_DIR}/share/applications/com.zfleeman.engram.desktop" \
    > "${PREFIX}/share/applications/com.zfleeman.engram.desktop"
chmod 644 "${PREFIX}/share/applications/com.zfleeman.engram.desktop"

if [ -f "${SRC_DIR}/share/icons/hicolor/512x512/apps/engram.png" ]; then
    install -m 644 "${SRC_DIR}/share/icons/hicolor/512x512/apps/engram.png" \
        "${PREFIX}/share/icons/hicolor/512x512/apps/engram.png"
    gtk-update-icon-cache -f -t "${PREFIX}/share/icons/hicolor" 2>/dev/null || true
fi
update-desktop-database "${PREFIX}/share/applications" 2>/dev/null || true

if [ "$(id -u)" -ne 0 ] && command -v systemctl >/dev/null 2>&1; then
    SYSTEMD_USER_DIR="${HOME}/.config/systemd/user"
    mkdir -p "${SYSTEMD_USER_DIR}"
    sed "s|@ENGRAM_CLI_PATH@|${PREFIX}/bin/engram-cli|g" \
        "${SRC_DIR}/lib/systemd/user/engram-sync.service" \
        > "${SYSTEMD_USER_DIR}/engram-sync.service"
    install -m 644 "${SRC_DIR}/lib/systemd/user/engram-sync.timer" \
        "${SYSTEMD_USER_DIR}/engram-sync.timer"
    systemctl --user daemon-reload 2>/dev/null || true
    systemctl --user enable --now engram-sync.timer 2>/dev/null || true
elif [ "$(id -u)" -eq 0 ]; then
    mkdir -p "${PREFIX}/lib/systemd/user"
    sed "s|@ENGRAM_CLI_PATH@|${PREFIX}/bin/engram-cli|g" \
        "${SRC_DIR}/lib/systemd/user/engram-sync.service" \
        > "${PREFIX}/lib/systemd/user/engram-sync.service"
    install -m 644 "${SRC_DIR}/lib/systemd/user/engram-sync.timer" \
        "${PREFIX}/lib/systemd/user/engram-sync.timer"
fi

echo "==> Installed Engram into ${PREFIX}"
echo "    App:     ${PREFIX}/bin/engram"
echo "    CLI:     ${PREFIX}/bin/engram-cli"
echo "    Desktop: ${PREFIX}/share/applications/com.zfleeman.engram.desktop"
EOF
chmod 755 "${STAGE_DIR}/install.sh"

cat > "${STAGE_DIR}/uninstall.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

PREFIX="${PREFIX:-${HOME}/.local}"
if [ "$(id -u)" -ne 0 ] && command -v systemctl >/dev/null 2>&1; then
    systemctl --user disable --now engram-sync.timer 2>/dev/null || true
    rm -f "${HOME}/.config/systemd/user/engram-sync.service" "${HOME}/.config/systemd/user/engram-sync.timer"
    systemctl --user daemon-reload 2>/dev/null || true
fi
rm -f \
    "${PREFIX}/bin/engram" \
    "${PREFIX}/bin/engram-cli" \
    "${PREFIX}/share/applications/com.zfleeman.engram.desktop" \
    "${PREFIX}/share/icons/hicolor/512x512/apps/engram.png"
rm -rf "${PREFIX}/libexec/engram" "${PREFIX}/lib/engram"
update-desktop-database "${PREFIX}/share/applications" 2>/dev/null || true
gtk-update-icon-cache -f -t "${PREFIX}/share/icons/hicolor" 2>/dev/null || true
echo "==> Uninstalled Engram from ${PREFIX} (your notes in ~/.local/share/engram were kept)."
EOF
chmod 755 "${STAGE_DIR}/uninstall.sh"

mkdir -p "${ROOT_DIR}/dist"

TAR_NAME="engram-${VERSION}-linux-${DISTRO}-${ARCH}.tar.gz"
TAR_PATH="${ROOT_DIR}/dist/${TAR_NAME}"

build_tar() {
    echo "==> Building ${TAR_PATH}..."
    tar -C "${WORK_DIR}" -czf "${TAR_PATH}" "engram-${VERSION}"
}

build_arch() {
    [ -f "${TAR_PATH}" ] || build_tar
    local tar_sha
    tar_sha="$(sha256sum "${TAR_PATH}" | awk '{print $1}')"

    # Always emit AUR-ready PKGBUILD + engram.install pointing at the GitHub Release tarball
    sed \
        -e "s|@VERSION@|${VERSION}|g" \
        -e "s|@ARCH@|${ARCH}|g" \
        -e "s|@REPO@|${REPO}|g" \
        -e "s|@SHA256@|${tar_sha}|g" \
        "${ROOT_DIR}/packaging/linux/arch/PKGBUILD.in" \
        > "${ROOT_DIR}/dist/PKGBUILD"
    install -m 644 "${ROOT_DIR}/packaging/linux/arch/engram.install" "${ROOT_DIR}/dist/engram.install"

    if ! command -v makepkg >/dev/null 2>&1; then
        echo "warning: makepkg not found — wrote dist/PKGBUILD only" >&2
        return 0
    fi
    if [ "$(id -u)" -eq 0 ]; then
        echo "error: makepkg cannot run as root — run package-linux.sh as a non-root user for --formats arch" >&2
        exit 1
    fi

    echo "==> Building Arch/Omarchy package via makepkg..."
    local pkg_work="${WORK_DIR}/archpkg"
    mkdir -p "${pkg_work}"
    cp "${ROOT_DIR}/dist/PKGBUILD" "${pkg_work}/PKGBUILD"
    cp "${ROOT_DIR}/dist/engram.install" "${pkg_work}/engram.install"
    cp "${TAR_PATH}" "${pkg_work}/${TAR_NAME}"

    # Use local tarball for makepkg while preserving the GitHub Release URL in dist/PKGBUILD
    sed -i "s|^source=.*|source=(\"${TAR_NAME}\")|" "${pkg_work}/PKGBUILD"

    (cd "${pkg_work}" && makepkg -f --noconfirm --nodeps)
    cp "${pkg_work}"/engram-bin-"${VERSION}"-1-"${ARCH}".pkg.tar.* "${ROOT_DIR}/dist/"
}

build_deb() {
    command -v dpkg-deb >/dev/null 2>&1 || { echo "error: dpkg-deb not found" >&2; exit 1; }
    echo "==> Building Debian/Ubuntu .deb package..."
    local deb_root="${WORK_DIR}/debpkg"
    local installed_kb
    installed_kb="$(du -sk "${STAGE_DIR}" | awk '{print $1}')"

    mkdir -p \
        "${deb_root}/DEBIAN" \
        "${deb_root}/usr/bin" \
        "${deb_root}/usr/libexec/engram" \
        "${deb_root}/usr/lib/engram" \
        "${deb_root}/usr/lib/systemd/user" \
        "${deb_root}/usr/share/applications" \
        "${deb_root}/usr/share/icons/hicolor/512x512/apps"

    cp -a "${STAGE_DIR}/bin/." "${deb_root}/usr/bin/"
    cp -a "${STAGE_DIR}/libexec/engram/." "${deb_root}/usr/libexec/engram/"
    cp -a "${STAGE_DIR}/lib/engram/." "${deb_root}/usr/lib/engram/"
    cp -a "${STAGE_DIR}/share/applications/." "${deb_root}/usr/share/applications/"
    if [ -f "${STAGE_DIR}/share/icons/hicolor/512x512/apps/engram.png" ]; then
        cp -a "${STAGE_DIR}/share/icons/hicolor/512x512/apps/engram.png" \
            "${deb_root}/usr/share/icons/hicolor/512x512/apps/"
    fi
    sed 's|@ENGRAM_CLI_PATH@|/usr/bin/engram-cli|g' \
        "${STAGE_DIR}/lib/systemd/user/engram-sync.service" \
        > "${deb_root}/usr/lib/systemd/user/engram-sync.service"
    chmod 644 "${deb_root}/usr/lib/systemd/user/engram-sync.service"
    install -m 644 "${STAGE_DIR}/lib/systemd/user/engram-sync.timer" \
        "${deb_root}/usr/lib/systemd/user/engram-sync.timer"

    cat > "${deb_root}/DEBIAN/control" <<EOF
Package: engram
Version: ${VERSION}
Section: editors
Priority: optional
Architecture: ${DEB_ARCH}
Installed-Size: ${installed_kb}
Maintainer: Zach Fleeman <https://github.com/${REPO}>
Homepage: https://github.com/${REPO}
Depends: libgtk-4-1, libadwaita-1-0, libwebkitgtk-6.0-4, libsqlite3-0, libssl3t64 | libssl3, zlib1g, libcurl4t64 | libcurl4, libxml2, libsecret-tools, procps
Recommends: gnome-keyring | kwalletmanager
Description: Local-first Markdown notes app with live formatting, encryption, and sync
 Engram is a native GTK4 / Libadwaita + WebKitGTK 6.0 Markdown notes app with
 live interactive formatting, nested tags, zero-knowledge note encryption,
 cross-platform sync (iCloud, WebDAV, Linked Folder, Folder Sync), and engram-cli
 with a built-in MCP server.
EOF

    cat > "${deb_root}/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
update-desktop-database -q /usr/share/applications 2>/dev/null || true
gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
EOF
    chmod 755 "${deb_root}/DEBIAN/postinst"

    cat > "${deb_root}/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
update-desktop-database -q /usr/share/applications 2>/dev/null || true
gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
EOF
    chmod 755 "${deb_root}/DEBIAN/postrm"

    dpkg-deb --build --root-owner-group "${deb_root}" "${ROOT_DIR}/dist/engram_${VERSION}_${DEB_ARCH}.deb"
}

build_rpm() {
    command -v rpmbuild >/dev/null 2>&1 || { echo "error: rpmbuild not found" >&2; exit 1; }
    echo "==> Building Fedora .rpm package..."
    local rpm_top="${WORK_DIR}/rpmbuild"
    mkdir -p "${rpm_top}"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}

    sed \
        -e "s|@VERSION@|${VERSION}|g" \
        -e "s|@REPO@|${REPO}|g" \
        -e "s|@STAGE_DIR@|${STAGE_DIR}|g" \
        "${ROOT_DIR}/packaging/linux/engram.spec.in" \
        > "${rpm_top}/SPECS/engram.spec"

    rpmbuild -bb --define "_topdir ${rpm_top}" "${rpm_top}/SPECS/engram.spec"
    cp "${rpm_top}"/RPMS/"${ARCH}"/engram-"${VERSION}"-1*."${ARCH}".rpm \
        "${ROOT_DIR}/dist/engram-${VERSION}-1.${ARCH}.rpm"
}

IFS=',' read -r -a FMT_LIST <<< "${FORMATS}"
for fmt in "${FMT_LIST[@]}"; do
    case "${fmt}" in
        tar) build_tar ;;
        arch) build_arch ;;
        deb) build_deb ;;
        rpm) build_rpm ;;
        *) echo "error: unsupported format '${fmt}' (expected tar,arch,deb,rpm)" >&2; exit 1 ;;
    esac
done

echo
echo "==> Built Linux release artifacts in dist/:"
ls -lh "${ROOT_DIR}/dist/"
(cd "${ROOT_DIR}/dist" && sha256sum engram* 2>/dev/null || true)
