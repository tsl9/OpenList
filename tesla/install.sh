#!/bin/bash
#
# OpenList for Tesla - one-command installer (no PlaidBox required).
#
#   curl -fsSL https://raw.githubusercontent.com/tsl9/OpenList/main/tesla/install.sh | bash
#
# What it does, using only reversible in-memory bind mounts (zero writes to the
# read-only root filesystem, exactly the mechanism PlaidBox uses):
#   1. unpacks the app package to the persistent partition (/opt/games) and keeps
#      the package, this installer and a copy of the settings on the USB stick
#      (/mnt/usb/.app/openlist, created if missing),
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
# Re-run the same command any time to upgrade. After a reboot run the saved
# copy, which needs no network:  bash /mnt/usb/.app/openlist/install.sh
# Uninstall with:  ... | bash -s -- --uninstall
#
# Requires: a car you have root on, in Park. Run as root.
set -euo pipefail

APP_ID="openlist.server"
APP_NAME="OpenList"
PKG_VERSION="1.0.20"

# --- paths (all overridable, which is how the test harness fakes a car) ------
WEBAPPS="${OL_TESLA_WEBAPPS:-/usr/tesla/UI/assets/web-apps}"
VARS="${OL_TESLA_VARS:-/etc/sandbox.d/vars}"
RUN="${OL_TESLA_RUN:-/run/openlist-tesla}"
# The program runs from the car's own persistent partition:
PERSIST="${OL_TESLA_PERSIST:-/opt/games/usr/${APP_ID}}"
DATA="${OL_TESLA_DATA:-/opt/games/var/Plugin.${APP_ID}}"
# The USB stick only holds a backup, used to seed the car at start-up:
#   pkg/   the package        install.sh   this script (offline restore)
#   data/  a copy of the configuration, refreshed whenever it changes
HOME_DIR="${OL_TESLA_HOME:-/mnt/usb/.app/openlist}"
PKG_DIR="$HOME_DIR/pkg"
USB_DATA="$HOME_DIR/data"
USB_OK=0
SVC_DIR="$RUN/services/$APP_ID"
SV_BIN="${OL_TESLA_SV:-sv}"
GET_DV="${OL_TESLA_GET_DV:-/usr/local/bin/get-local-dv}"
SV_RUN_DIR="${OL_TESLA_SV_RUN_DIR:-/etc/sv}"
RUNSVDIR="${OL_TESLA_RUNSVDIR:-/run/runit/runsvdir}"
SV_NAME="openlist"
BRIDGE_PORT="${OL_TESLA_BRIDGE_PORT:-5245}"
DEFAULT_URL="https://raw.githubusercontent.com/tsl9/OpenList/main/tesla/dist"
SELF_URL="${OL_TESLA_SELF_URL:-https://raw.githubusercontent.com/tsl9/OpenList/main/tesla/install.sh}"

# --- options ----------------------------------------------------------------
MODE="install"
PKG_FILE=""
BASE_URL="$DEFAULT_URL"
DO_RELOAD=1
PORT_OVERRIDE=""
PURGE=0
FORCE_UPDATE=0
FAKE="${OL_TESLA_FAKE:-0}"

usage() {
    cat <<EOF
OpenList for Tesla installer

  install.sh [options]
    --pkg FILE       install from a local .tpkg.tar.gz instead of downloading
    --home DIR       backup folder on the USB stick: package, installer and a copy
                     of the configuration (default: /mnt/usb/.app/openlist)
    --update         download the package again even if a saved copy exists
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
        --home) HOME_DIR="${2:-}"; PKG_DIR="$HOME_DIR/pkg"; USB_DATA="$HOME_DIR/data"; shift 2 ;;
        --update) FORCE_UPDATE=1; shift ;;
        --url) BASE_URL="${2:-}"; shift 2 ;;
        --port) PORT_OVERRIDE="${2:-}"; shift 2 ;;
        --no-reload) DO_RELOAD=0; shift ;;
        --uninstall) MODE="uninstall"; shift ;;
        --purge) PURGE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage; exit 2 ;;
    esac
done

say()  { printf '\033[36m==>\033[0m %s\n' "$*" >&2; }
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
# True when this script is the saved copy inside HOME_DIR (offline restore),
# as opposed to being piped from the network (install / upgrade).
running_saved_copy() {
    local self="${BASH_SOURCE[0]:-}"
    [ -n "$self" ] && [ -f "$self" ] && [ "$(cd "$(dirname "$self")" 2>/dev/null && pwd -P)" = "$(cd "$HOME_DIR" 2>/dev/null && pwd -P)" ]
}

fetch_pkg() {
    local name="${APP_ID}-${PKG_VERSION}.tpkg.tar.gz"
    local dst="$RUN/pkg/$name"
    mkdir -p "$RUN/pkg"
    if [ -n "$PKG_FILE" ]; then
        [ -f "$PKG_FILE" ] || die "package not found: $PKG_FILE"
        cp -f "$PKG_FILE" "$dst"
    elif [ "$FORCE_UPDATE" != 1 ] && running_saved_copy && [ -s "$PKG_DIR/$name" ]; then
        say "using the saved package $PKG_DIR/$name"
        cp -f "$PKG_DIR/$name" "$dst"
    else
        local url="$BASE_URL/$name"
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

# The USB stick is usually exFAT: no owners, modes or links, so copy plainly.
copy_tree() {
    cp -R "$1" "$2" 2>/dev/null || cp -r "$1" "$2"
}

# The USB stick is optional: without it the program still installs and runs,
# there is just no backup and no offline restore.
prepare_home() {
    USB_OK=0
    mkdir -p "$HOME_DIR" 2>/dev/null || true
    if [ -d "$HOME_DIR" ] && ( : > "$HOME_DIR/.write-test" ) 2>/dev/null; then
        rm -f "$HOME_DIR/.write-test"
        mkdir -p "$PKG_DIR" "$USB_DATA" 2>/dev/null && USB_OK=1
    fi
    [ "$USB_OK" = 1 ] || warn "USB folder $HOME_DIR is not available: installing without a backup copy"
}

# Start-up seeding: bring the configuration saved on the USB stick back to the
# car, unless the car holds changes that never reached the stick.
restore_from_usb() {
    [ "$USB_OK" = 1 ] && [ -s "$USB_DATA/data/data.db" ] || return 0
    local usb_stamp int_stamp
    usb_stamp="$(cat "$USB_DATA/backup.stamp" 2>/dev/null || stat -c %Y "$USB_DATA/data/data.db" 2>/dev/null || echo 1)"
    int_stamp="$(cat "$DATA/backup.stamp" 2>/dev/null || echo 0)"
    if [ -s "$DATA/data/data.db" ]; then
        if [ -e "$DATA/backup.dirty" ]; then
            say "the car has newer settings than the USB stick: keeping them (they will be saved to the stick)"
            return 0
        fi
        if [ "$usb_stamp" = "$int_stamp" ]; then
            return 0
        fi
    fi
    say "restoring settings from $USB_DATA"
    mkdir -p "$DATA/data"
    rm -f "$DATA/data/data.db" "$DATA/data/data.db-wal" "$DATA/data/data.db-shm"
    local f
    for f in data.db data.db-wal data.db-shm; do
        [ -f "$USB_DATA/data/$f" ] && cp -f "$USB_DATA/data/$f" "$DATA/data/$f"
    done
    [ -f "$USB_DATA/settings.env" ] && cp -f "$USB_DATA/settings.env" "$DATA/settings.env"
    [ -f "$USB_DATA/commands.json" ] && cp -f "$USB_DATA/commands.json" "$DATA/commands.json"
    printf '%s\n' "$usb_stamp" > "$DATA/backup.stamp"
    rm -f "$DATA/backup.dirty"
}

# Keep the package, this installer and a short how-to next to the data, so the
# car can be restored after a reboot without any network.
save_installer() {
    [ "$USB_OK" = 1 ] || return 0
    local tgz="$1" name
    name="$(basename "$tgz")"
    find "$PKG_DIR" -maxdepth 1 -name "${APP_ID}-*.tpkg.tar.gz" ! -name "$name" -delete 2>/dev/null || true
    [ -s "$PKG_DIR/$name" ] && cmp -s "$tgz" "$PKG_DIR/$name" || cp -f "$tgz" "$PKG_DIR/$name"
    local self="${BASH_SOURCE[0]:-}"
    if running_saved_copy; then
        :
    elif [ -n "$self" ] && [ -f "$self" ]; then
        cp -f "$self" "$HOME_DIR/install.sh"
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL -m 60 -o "$HOME_DIR/install.sh.part" "$SELF_URL" && mv -f "$HOME_DIR/install.sh.part" "$HOME_DIR/install.sh" \
            || { rm -f "$HOME_DIR/install.sh.part"; warn "could not save a copy of the installer to $HOME_DIR"; }
    fi
    cat > "$HOME_DIR/README.txt" <<EOT
OpenList for Tesla $PKG_VERSION  -  backup folder ($HOME_DIR)

The program itself runs from the car ($PERSIST, settings in $DATA).
This folder only keeps what is needed to bring it back:

  pkg/         the installed package
  install.sh   installer
  data/        copy of the settings and configured storages, refreshed
               automatically whenever they change while the stick is plugged in

After a car reboot (no network needed) - reinstalls and restores the settings:
  bash $HOME_DIR/install.sh

Upgrade to the latest version (needs network):
  curl -fsSL $SELF_URL | bash

Uninstall (keeps the settings):
  bash $HOME_DIR/install.sh --uninstall
EOT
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
    copy_tree "$top" "$PERSIST" || die "cannot write $PERSIST"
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
        export OPENLIST_TESLA_USB_HOME="$HOME_DIR"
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
    # The bridge runs detached (its own watchdog); stop it too on reinstall/uninstall.
    local bpid
    bpid="$(cat "$SVC_DIR/bridge.pid" 2>/dev/null || true)"
    if [[ "$bpid" =~ ^[0-9]+$ ]] && kill -0 "$bpid" 2>/dev/null; then
        kill -TERM "$bpid" 2>/dev/null || true
    fi
    rm -f "$SVC_DIR/bridge.pid"
}

# Hook the service into the car's own runit supervision, so the car restarts it
# even when our processes are swept together. This is purely additive: it drops
# ONE service symlink into the active run-mode directories that runsvdir already
# scans; it never edits, removes or re-points any existing service or mode.
# (On this platform allplay-tesla already owns the run-mode redirection; we add
# alongside it, we do not touch it.)
setup_car_persistence() {
    [ "${OL_TESLA_PERSIST_BOOT:-1}" = 1 ] || return 0
    [ -d "$RUNSVDIR" ] || { warn "car runit not found at $RUNSVDIR; relying on the watchdog only"; return 0; }
    local svdir="$RUN/sv/$SV_NAME"
    mkdir -p "$svdir"
    # runit runs this foreground; service/run is a long-lived loop (singleton-locked).
    cat > "$svdir/run" <<EOT
#!/bin/sh
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export OPENLIST_TESLA_APP_DIR="$PERSIST"
export OPENLIST_TESLA_DATA_DIR="$DATA"
export OPENLIST_TESLA_SVC_DIR="$SVC_DIR"
export OPENLIST_TESLA_LOG="${OL_TESLA_LOG:-/var/log/openlist-tesla.log}"
export OPENLIST_TESLA_BRIDGE_PORT="$BRIDGE_PORT"
export OPENLIST_TESLA_USB_HOME="$HOME_DIR"
exec /bin/bash "$PERSIST/service/run"
EOT
    chmod 755 "$svdir/run"
    # Add our symlink into every writable run-mode directory runsvdir watches,
    # so it is supervised now and stays supervised across mode switches.
    local added=0 m target
    for m in "$RUNSVDIR"/*; do
        [ -e "$m" ] || continue
        case "$(basename "$m")" in current|previous|run-modes) continue ;; esac
        target="$(readlink -f "$m" 2>/dev/null || echo "$m")"
        [ -d "$target" ] || continue
        ( : > "$target/.ol-write-test" ) 2>/dev/null || continue
        rm -f "$target/.ol-write-test"
        ln -sfn "$svdir" "$target/$SV_NAME" 2>/dev/null && added=$((added+1))
    done
    if [ "$added" -gt 0 ]; then
        say "wired into the car launcher supervision (runit), $added run-mode(s); it will be restarted automatically"
    else
        warn "could not add to any writable run-mode; relying on the watchdog only"
    fi
}

remove_car_persistence() {
    [ -d "$RUNSVDIR" ] || return 0
    local m target
    for m in "$RUNSVDIR"/*; do
        [ -e "$m" ] || continue
        target="$(readlink -f "$m" 2>/dev/null || echo "$m")"
        [ -L "$target/$SV_NAME" ] && rm -f "$target/$SV_NAME" 2>/dev/null || true
    done
    # ask runit to stop our supervised service if the control tool is present
    command -v sv >/dev/null 2>&1 && sv -w 5 force-stop "$SV_NAME" 2>/dev/null || true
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
    prepare_home
    local tgz
    tgz="$(fetch_pkg)"
    say "installing $APP_NAME $PKG_VERSION"
    unpack_pkg "$tgz"
    save_installer "$tgz"
    stop_service
    restore_from_usb
    # 1.0.11 / 1.0.20 ran the program from the USB stick: that copy is not needed any more
    if [ "$USB_OK" = 1 ]; then
        rm -rf "$HOME_DIR/app" "$USB_DATA/data/log" "$USB_DATA/data/temp" "$USB_DATA/data/config.json" 2>/dev/null || true
    fi
    snapshot_stock
    build_overlay
    start_service
    setup_car_persistence
    reload_launcher
    local port="${PORT_OVERRIDE:-5244}"
    [ -f "$DATA/settings.env" ] && port="$(sed -n 's/^PORT=//p' "$DATA/settings.env" | head -n1 || echo "$port")"
    cat <<EOF

$APP_NAME is installed.
  • Tap the "$APP_NAME" icon in the car's app drawer to open the manager.
  • Other in-car apps can call it at http://127.0.0.1:${port:-5244}
  • It auto-restarts if it crashes.
  • The program runs from the car; a backup of the settings is kept in
    $HOME_DIR and refreshed whenever they change (when the stick is plugged in).
  • After a car reboot run:  bash $HOME_DIR/install.sh   (no network needed)
  • Uninstall:               bash $HOME_DIR/install.sh --uninstall
EOF
}

do_uninstall() {
    need_root
    say "removing $APP_NAME"
    remove_car_persistence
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
        rm -rf "$DATA" "$PKG_DIR" "$USB_DATA" "$HOME_DIR/install.sh" "$HOME_DIR/README.txt"
        rmdir "$HOME_DIR" 2>/dev/null || true
        say "stored config and data deleted"
    else
        say "kept the settings in $DATA and the backup in $HOME_DIR (use --purge to delete them too)"
    fi
    reload_launcher
    say "done: the app bar and sandbox are back to stock (fully restored on reboot regardless)."
}

case "$MODE" in
    install) do_install ;;
    uninstall) do_uninstall ;;
esac
