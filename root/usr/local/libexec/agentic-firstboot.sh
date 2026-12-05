#!/bin/bash
set -euo pipefail

# --- Live first-boot progress ---------------------------------------------
# A KDE watcher (agentic-firstboot-ui.sh) reads this atomic status file and
# renders a kdialog progress bar during login. The producer writes the current
# percentage (line 1) and status message (line 2), atomically, and the EXIT
# trap removes the file so reboots never show a stale popup. /run/ is used
# instead of /tmp/ so it survives systemd PrivateTmp isolation and user
# switches, and is always cleaned up on reboot.
# Initialization marker written by the llamora-base RPM post-install
# (/usr/libexec/llamora/llamora-postinstall.sh). This script only reads it,
# never writes it: if the system is already initialized, the live-image
# first-boot update is skipped.
INIT_MARKER="/var/lib/llamora/.initialized"
PROGRESS_FILE="/run/agentic-firstboot-progress"

cleanup_progress() {
    rm -f "${PROGRESS_FILE}" "${PROGRESS_FILE}.tmp"
}
trap cleanup_progress EXIT

set_progress() {
    # Atomic write (temp file + chmod + rename) so the watcher never reads a
    # half-written status line.
    printf "%s%% %s\n" "$1" "$2"
    printf "%s\n%s\n" "$1" "$2" > "${PROGRESS_FILE}.tmp"
    chmod 0644 "${PROGRESS_FILE}.tmp"
    mv "${PROGRESS_FILE}.tmp" "${PROGRESS_FILE}"
}

if [ -e "${INIT_MARKER}" ]; then
    systemctl disable --now agentic-firstboot.service 2>/dev/null || true
    exit 0
fi

set_progress 0 "Waiting for internet..."

# Use dnf itself to prove connectivity: --refresh forces a repo sync, so a
# reachable network + working repos is the real precondition. Exits non-zero
# when the network or any configured repo is unreachable, so the loop keeps
# retrying until the live system is actually online.
while true; do
    if nmcli -t -f STATE general | grep -qx connected; then
        if dnf check-upgrade --refresh >/dev/null 2>&1; then
            break
        fi
    fi

    sleep 15
done

set_progress 1 "Updating..."
dnf upgrade -y --refresh
set_progress 100 "Llamora setup complete! You may want to reboot."

sleep 2
cleanup_progress

# Service no longer runs again: we drop the enablement so a stray boot can't
# re-trigger setup. The marker itself is owned by the llamora-base RPM
# post-install; re-runs are short-circuited by the check at the top of this
# script. The timer was removed in favor of enabling the service directly.
systemctl disable --now agentic-firstboot.service 2>/dev/null || true
