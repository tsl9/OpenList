#!/bin/bash
#
# OpenList for Tesla - one-command installer (no PlaidBox required).
#
#   curl -fsSL https://raw.githubusercontent.com/tsl9/OpenList/main/tesla/install.sh | bash
#
# What it does, using only reversible in-memory bind mounts (zero writes to the
# read-only root filesystem, exactly the mechanism PlaidBox uses):
#   1. unpacks the app package to the persistent partition (/opt/games),
#   2. overlays the stock Chromium WebApp directory with a copy that also
#      contains OpenList, so an "OpenList" icon appears in the car's app bar,
#   3. starts the background OpenList service (reachable by other in-car apps at
#      127.0.0.1:<port>, inside every Chromium namespace too),
#   4. restarts the launcher (QtCar) in Park so the icon shows up.
#
# No firmware offsets are needed: a WebApp dock icon is registered through the
# web-apps directory, not by patching QtCar in memory (that is only what native
# Qt plugins such as allplay-tesla need). So this one script works across AMD
# (infoz) and Intel (ice) cars and firmware versions.
#
# Re-run the same command any time to upgrade or to restore after a reboot
# (settings and storage live on the persistent partition and are kept).
# Uninstall with:  ... | bash -s -- --uninstall
#
# Requires: a car you have root on, in Park. Run as root.
set -euo pipefail

APP_ID="openlist.server"
APP_NAME="OpenList"
PKG_VERSION="1.0.0"

# --- paths (all overridable, which is how the test harness fakes a car) ------
WEBAPPS="${OL_TESLA_WEBAPPS:-/usr/tesla/UI/assets/web-apps}"
VARS="${OL_TESLA_VARS:-/etc/sandbox.d/vars}"
RUN="${OL_TESLA_RUN:-/run/openlist-tesla}"
PERSIST="${OL_TESLA_PERSIST:-/opt/games/usr/${APP_ID}}"
DATA="${OL_TESLA_DATA:-/opt/games/var/Plugin.${APP_ID}}"
SVC_DIR="$RUN/services/$APP_ID"
SV_BIN="${OL_TESLA_SV:-sv}"
GET_DV="${OL_TESLA_GET_DV:-/usr/local/bin/get-local-dv}"
SV_RUN_DIR="${OL_TESLA_SV_RUN_DIR:-/etc/sv}"
BRIDGE_PORT="${OL_TESLA_BRIDGE_PORT:-5245}"
DEFAULT_URL="https://github.com/tsl9/OpenList/releases/download/tesla-v${PKG_VERSION}"

# --- options ----------------------------------------------------------------
MODE="install"
PKG_FILE=""
BASE_URL="$DEFAULT_URL"
DO_RELOAD=1
PORT_OVERRIDE=""
PURGE=0
FAKE="${OL_TESLA_FAKE:-0}"

usage() {
    cat <<EOF
OpenList for Tesla installer

  install.sh [options]
    --pkg FILE       install from a local .tpkg.tar.gz instead of downloading
    --url BASE       download base URL (default: $DEFAULT_URL)
    --port N         HTTP port for the OpenList service (default: 5244)
    --no-reload      do not restart QtCar (icon appears after the next restart)
    --uninstall      remove the overlay and service, restore stock (keeps data)
    --purge          with --uninstall, also delete stored config and data
    -h, --help       this help
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --pkg) PKG_FILE="${2:-}"; shift 2 ;;
        --url) BASE_URL="${2:-}"; shift 2 ;;
        --port) PORT_OVERRIDE="${2:-}"; shift 2 ;;
        --no-reload) DO_RELOAD=0; shift ;;
        --uninstall) MODE="uninstall"; shift ;;
        --purge) PURGE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage; exit 2 ;;
    esac
done

say()  { printf '\033[36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

is_mounted() { mountpoint -q "$1" 2>/dev/null; }

need_root() {
    [ "$(id -u)" = "0" ] || die "must run as root (you have root on the car via your own method)"
}

detect_http_port() {
    local f port
    for f in "$SV_RUN_DIR/chromium-webapp-http/run" "$SV_RUN_DIR/chromium1-webapp-http/run"; do
        [ -r "$f" ] || continue
        port="$(sed -nE 's/^[[:space:]]*LISTENING_PORT=["'\'']?([0-9]+).*/\1/p' "$f" 2>/dev/null | head -n1 || true)"
        if [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -gt 1024 ]; then
            echo "$port"; return
        fi
    done
    echo 49508
}

gear_state() {
    local g=""
    if [ -x "$GET_DV" ]; then
        g="$(timeout 1 "$GET_DV" VehicleService VAPI_gear 2>/dev/null | sed -n "s/.*'\([^']*\)'.*/\1/p" | head -n1 || true)"
    fi
    echo "${g:-P}"
}

in_park() {
    case "$(gear_state)" in
        P|Park|PARK|"<invalid>"|"") return 0 ;;
        *) return 1 ;;
    esac
}

# Move ourselves out of any restrictive cgroup, like PlaidBox does, so the
# background service we spawn is not killed with our shell's slice.
escape_cgroup() {
    local cg
    for cg in /sys/fs/cgroup/memory/cgroup.procs /sys/fs/cgroup/pids/cgroup.procs /sys/fs/cgroup/cgroup.procs; do
        [ -w "$cg" ] && printf '%s\n' "$$" > "$cg" 2>/dev/null || true
    done
}

# ---------------------------------------------------------------- package ----
fetch_pkg() {
    local dst="$RUN/pkg/${APP_ID}-${PKG_VERSION}.tpkg.tar.gz"
    mkdir -p "$RUN/pkg"
    if [ -n "$PKG_FILE" ]; then
        [ -f "$PKG_FILE" ] || die "package not found: $PKG_FILE"
        cp -f "$PKG_FILE" "$dst"
    else
        local url="$BASE_URL/${APP_ID}-${PKG_VERSION}.tpkg.tar.gz"
        say "downloading $url"
        if command -v curl >/dev/null 2>&1; then
            curl -fL --retry 3 -o "$dst.part" "$url" || die "download failed (use --pkg to sideload over SSH instead)"
        elif command -v wget >/dev/null 2>&1; then
            wget -q -O "$dst.part" "$url" || die "download failed"
        else
            die "need curl or wget, or pass --pkg FILE"
        fi
        mv -f "$dst.part" "$dst"
    fi
    echo "$dst"
}

unpack_pkg() {
    local tgz="$1"
    local tmp="$RUN/unpack"
    rm -rf "$tmp"; mkdir -p "$tmp"
    tar -xzf "$tgz" -C "$tmp" || die "cannot unpack package"
    local top="$tmp/$APP_ID"
    [ -d "$top" ] || die "package does not contain $APP_ID"
    [ -f "$top/tpkg.json" ] && [ -f "$top/bin/openlist" ] && [ -f "$top/service/run" ] \
        || die "package is incomplete"
    # Install into the persistent partition (survives reboot / OTA). PERSIST is
    # the app directory itself, so replace it wholesale (settings live in DATA).
    mkdir -p "$(dirname "$PERSIST")"
    chmod -R u+w "$PERSIST" 2>/dev/null || true
    rm -rf "$PERSIST"
    mv -f "$top" "$PERSIST"
    rm -rf "$tmp"
    chmod 755 "$PERSIST/bin/openlist" "$PERSIST/service/run" 2>/dev/null || true
    printf '%s-tesla.%s\n' "v4.2.10" "$PKG_VERSION" > "$PERSIST/VERSION" 2>/dev/null || true
}

# ------------------------------------------------------------ app-bar icon ---
snapshot_stock() {
    mkdir -p "$RUN/stock/web-apps" "$RUN/stock/sandbox-vars"
    if ! is_mounted "$RUN/stock/web-apps"; then
        is_mounted "$WEBAPPS" && umount -l "$WEBAPPS" 2>/dev/null || true
        mount --bind "$WEBAPPS" "$RUN/stock/web-apps"
    fi
    if ! is_mounted "$RUN/stock/sandbox-vars"; then
        is_mounted "$VARS" && umount -l "$VARS" 2>/dev/null || true
        mount --bind "$VARS" "$RUN/stock/sandbox-vars"
    fi
}

build_overlay() {
    local http_port merged="$RUN/merged-webapps" sv="$RUN/sandbox-vars"
    http_port="$(detect_http_port)"
    mkdir -p "$merged" "$sv"

    # Copy stock web-apps once (they are read-only squashfs; we need them all so
    # the launcher still shows every original app next to ours).
    local d bn
    for d in "$RUN/stock/web-apps"/*; do
        [ -d "$d" ] || continue
        bn="$(basename "$d")"
        [ -d "$merged/$bn" ] || cp -a "$d" "$merged/$bn"
    done
    # Drop a previous copy of our own app, then lay down the current one.
    chmod -R u+w "$merged/$APP_ID" 2>/dev/null || true
    rm -rf "$merged/$APP_ID"
    cp -a "$PERSIST" "$merged/$APP_ID"
    rm -rf "$merged/$APP_ID/bin" "$merged/$APP_ID/service" "$merged/$APP_ID/backend"  # launcher only needs the WebApp parts
    chmod -R u+rwX,go+rX "$merged/$APP_ID" 2>/dev/null || true

    # Point the WebApp at the car's real static-http port.
    if [ -f "$merged/$APP_ID/config" ]; then
        sed -i -E \
            -e "s#^export CHROMIUM_CONFIG_LOCAL_HTTP_DIRECTORY=.*#export CHROMIUM_CONFIG_LOCAL_HTTP_DIRECTORY=\"$WEBAPPS/$APP_ID/http\"#" \
            -e "s#http://127\.0\.0\.1:49508#http://127.0.0.1:${http_port}#g" \
            "$merged/$APP_ID/config"
    fi
    if [ -f "$merged/$APP_ID/webapp.json" ]; then
        sed -i -E "s#http://127\.0\.0\.1:49508#http://127.0.0.1:${http_port}#g" "$merged/$APP_ID/webapp.json"
    fi

    chmod 755 "$merged" 2>/dev/null || true
    if ! is_mounted "$WEBAPPS"; then
        mount --bind "$merged" "$WEBAPPS"
    fi

    # Teach the Chromium sandbox profiles about the overlaid directory.
    chmod -R u+w "$sv" 2>/dev/null || true
    rm -rf "${sv:?}"/*
    cp -a "$RUN/stock/sandbox-vars"/. "$sv/" 2>/dev/null || true
    local vf
    for vf in "$sv"/chromium*.vars; do
        [ -f "$vf" ] || continue
        if ! grep -q -- "-b${merged},${WEBAPPS}" "$vf"; then
            chmod u+w "$vf" 2>/dev/null || true
            sed -i "s|-b/usr,/usr|-b/usr,/usr -b${merged},${WEBAPPS}|g" "$vf"
        fi
    done
    chmod -R a+rX "$sv" 2>/dev/null || true
    if ! is_mounted "$VARS"; then
        mount --bind "$sv" "$VARS"
    fi
}

# -------------------------------------------------------------- service ------
start_service() {
    mkdir -p "$SVC_DIR" "$DATA"
    # Persist the chosen port before the supervisor reads it.
    if [ -n "$PORT_OVERRIDE" ]; then
        [[ "$PORT_OVERRIDE" =~ ^[0-9]+$ ]] && [ "$PORT_OVERRIDE" -ge 1024 ] && [ "$PORT_OVERRIDE" -le 65535 ] \
            || die "invalid --port $PORT_OVERRIDE"
        printf 'PORT=%s\nENABLED=1\n' "$PORT_OVERRIDE" > "$DATA/settings.env"
    fi
    stop_service
    cp -a "$PERSIST/service"/. "$SVC_DIR/" 2>/dev/null || die "package has no service/run"
    chmod 755 "$SVC_DIR/run" "$SVC_DIR/stop" 2>/dev/null || true
    local logf="${OL_TESLA_LOG:-/var/log/openlist-tesla.log}"
    (
        escape_cgroup
        export OPENLIST_TESLA_APP_DIR="$PERSIST"
        export OPENLIST_TESLA_DATA_DIR="$DATA"
        export OPENLIST_TESLA_SVC_DIR="$SVC_DIR"
        export OPENLIST_TESLA_BRIDGE_PORT="$BRIDGE_PORT"
        export OPENLIST_TESLA_LOG="$logf"
        exec </dev/null >>"$logf" 2>&1
        setsid /bin/bash "$SVC_DIR/run" &
        echo "$!" > "$SVC_DIR/service.pid"
    )
    say "background service started (pid $(cat "$SVC_DIR/service.pid" 2>/dev/null || echo ?))"
}

stop_service() {
    local pid
    pid="$(cat "$SVC_DIR/service.pid" 2>/dev/null || true)"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
        local i
        for i in $(seq 1 40); do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
        kill -KILL "$pid" 2>/dev/null || true
    fi
    rm -f "$SVC_DIR/service.pid"
}

reload_launcher() {
    [ "$DO_RELOAD" = 1 ] || { warn "skipping QtCar reload (--no-reload); the icon shows after the next restart"; return; }
    if [ "$FAKE" = 1 ]; then say "[fake] would run: $SV_BIN restart qtcar"; return; fi
    if ! in_park; then
        warn "car is not in Park, not restarting the launcher now."
        warn "shift to Park and run:  $SV_BIN restart qtcar   (or just re-run this installer)"
        return
    fi
    say "restarting the app launcher (QtCar)"
    "$SV_BIN" restart qtcar || warn "could not restart QtCar; shift to Park and run: $SV_BIN restart qtcar"
}

# ---------------------------------------------------------------- flows ------
do_install() {
    need_root
    if [ "$FAKE" != 1 ] && [ ! -d "$WEBAPPS" ]; then
        die "this does not look like a Tesla (missing $WEBAPPS). Run it on the car."
    fi
    escape_cgroup
    mkdir -p "$RUN"
    local tgz
    tgz="$(fetch_pkg)"
    say "installing $APP_NAME $PKG_VERSION"
    unpack_pkg "$tgz"
    snapshot_stock
    build_overlay
    start_service
    reload_launcher
    local port="${PORT_OVERRIDE:-5244}"
    [ -f "$DATA/settings.env" ] && port="$(sed -n 's/^PORT=//p' "$DATA/settings.env" | head -n1 || echo "$port")"
    cat <<EOF

$APP_NAME is installed.
  • Tap the "$APP_NAME" icon in the car's app drawer to open the manager.
  • Other in-car apps can call it at http://127.0.0.1:${port:-5244}
  • It auto-restarts if it crashes. After a car reboot, run this command again
    to restore it (your storage and settings are kept).
  • Uninstall:  this-command -- --uninstall
EOF
}

do_uninstall() {
    need_root
    say "removing $APP_NAME"
    stop_service
    is_mounted "$VARS" && umount -l "$VARS" 2>/dev/null || true
    is_mounted "$WEBAPPS" && umount -l "$WEBAPPS" 2>/dev/null || true
    local sdir
    for sdir in "$RUN/stock/web-apps" "$RUN/stock/sandbox-vars"; do
        is_mounted "$sdir" && umount -l "$sdir" 2>/dev/null || true
    done
    rm -rf "$RUN" 2>/dev/null || { sleep 0.3; rm -rf "$RUN" 2>/dev/null || true; }
    chmod -R u+w "$PERSIST" 2>/dev/null || true
    rm -rf "$PERSIST"
    if [ "$PURGE" = 1 ]; then
        rm -rf "$DATA"
        say "stored config and data deleted"
    else
        say "kept stored config and data in $DATA (use --purge to delete)"
    fi
    reload_launcher
    say "done: the app bar and sandbox are back to stock (fully restored on reboot regardless)."
}

case "$MODE" in
    install) do_install ;;
    uninstall) do_uninstall ;;
esac
