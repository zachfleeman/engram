#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="${HOME}/.local"
BIN_DIR="${PREFIX}/bin"
LIBEXEC_DIR="${PREFIX}/libexec/engram"
APP_DIR="${PREFIX}/share/applications"
ICON_DIR="${PREFIX}/share/icons/hicolor/512x512/apps"

# Include user-local Swift toolchain if present
if [ -d "${HOME}/.local/share/swift/usr/bin" ]; then
    export PATH="${HOME}/.local/share/swift/usr/bin:${PATH}"
fi

SWIFT_LIB_DIR=""
if [ -d "${HOME}/.local/share/swift/usr/lib/swift/linux" ]; then
    SWIFT_LIB_DIR="${HOME}/.local/share/swift/usr/lib/swift/linux"
fi

echo "==> Building Engram (Linux release)..."
cd "${ROOT_DIR}"
swift build -c release
OUT_DIR="$(swift build -c release --show-bin-path)"

mkdir -p "${BIN_DIR}" "${LIBEXEC_DIR}" "${APP_DIR}" "${ICON_DIR}"

install -m 755 "${OUT_DIR}/engram" "${LIBEXEC_DIR}/engram-bin"
install -m 755 "${OUT_DIR}/engram-cli" "${LIBEXEC_DIR}/engram-cli-bin"

# Wrapper ensures Swift runtime libs are always resolved cleanly from desktop launchers & shells
cat > "${BIN_DIR}/engram" <<EOF
#!/usr/bin/env bash
${SWIFT_LIB_DIR:+export LD_LIBRARY_PATH="${SWIFT_LIB_DIR}\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"}
exec "${LIBEXEC_DIR}/engram-bin" "\$@"
EOF
chmod 755 "${BIN_DIR}/engram"

cat > "${BIN_DIR}/engram-cli" <<EOF
#!/usr/bin/env bash
${SWIFT_LIB_DIR:+export LD_LIBRARY_PATH="${SWIFT_LIB_DIR}\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"}
exec "${LIBEXEC_DIR}/engram-cli-bin" "\$@"
EOF
chmod 755 "${BIN_DIR}/engram-cli"

if [ -f "${ROOT_DIR}/Resources/IconMaster.png" ]; then
    install -m 644 "${ROOT_DIR}/Resources/IconMaster.png" "${ICON_DIR}/engram.png"
    gtk-update-icon-cache -f -t "${PREFIX}/share/icons/hicolor" 2>/dev/null || true
fi

cat > "${APP_DIR}/com.zfleeman.engram.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Engram
Comment=Local-first Markdown notes
Exec=${BIN_DIR}/engram %u
Icon=engram
Terminal=false
Categories=Office;Utility;TextEditor;
StartupWMClass=com.zfleeman.engram
EOF

update-desktop-database "${APP_DIR}" 2>/dev/null || true

# Install & enable lightweight systemd --user background sync timer (runs only when GUI is closed)
SYSTEMD_USER_DIR="${HOME}/.config/systemd/user"
if command -v systemctl >/dev/null 2>&1; then
    mkdir -p "${SYSTEMD_USER_DIR}"
    cat > "${SYSTEMD_USER_DIR}/engram-sync.service" <<EOF
[Unit]
Description=Engram Background Note Sync
After=network-online.target

[Service]
Type=oneshot
Nice=10
IOSchedulingClass=idle
ExecCondition=/bin/sh -c '! pgrep -u "\$(id -u)" -x engram-bin >/dev/null 2>&1'
ExecStart=${BIN_DIR}/engram-cli sync
EOF

    cat > "${SYSTEMD_USER_DIR}/engram-sync.timer" <<EOF
[Unit]
Description=Sync Engram notes periodically when app is closed

[Timer]
OnBootSec=45s
OnUnitActiveSec=2min
RandomizedDelaySec=15s
Persistent=true

[Install]
WantedBy=timers.target
EOF

    systemctl --user daemon-reload 2>/dev/null || true
    systemctl --user enable --now engram-sync.timer 2>/dev/null || true
fi

echo "==> Installed:"
echo "    App:     ${BIN_DIR}/engram"
echo "    CLI:     ${BIN_DIR}/engram-cli"
echo "    Desktop: ${APP_DIR}/com.zfleeman.engram.desktop"
if [ -f "${SYSTEMD_USER_DIR}/engram-sync.timer" ]; then
    echo "    Timer:   ${SYSTEMD_USER_DIR}/engram-sync.timer (enabled)"
fi
