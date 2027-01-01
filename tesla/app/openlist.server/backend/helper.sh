#!/bin/bash
# OpenList for Tesla - privileged helper (PlaidBox L4).
#
# Called by PlaidBox in three ways:
#   * the manager UI:  TeslaAppStoreBridge.execHost(null, "<command> [args]")
#     (PlaidBox passes the whole string as ONE argument and allows ~10 s)
#   * the quick-switch centre:  switch-status | switch-on | switch-off | switch-toggle
#   * lifecycle hooks:  on-stop | on-uninstall
#
# Every UI command prints exactly one JSON object on stdout.
set -uo pipefail
exec 6>&- 7>&- 8>&- 9>&- 2>/dev/null || true
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

APP_ID="openlist.server"
APP_TITLE="OpenList 网盘服务"
STORE_DIR="${OPENLIST_TESLA_STORE_DIR:-/opt/games/usr/appstore}"
APP_DIR="${OPENLIST_TESLA_APP_DIR:-${STORE_DIR}/webapps/${APP_ID}}"
DATA_DIR="${OPENLIST_TESLA_DATA_DIR:-/opt/games/var/Plugin.${APP_ID}}"
RUN_DIR="${OPENLIST_TESLA_RUN_DIR:-/run/appstore}"
SVC_DIR="${OPENLIST_TESLA_SVC_DIR:-${RUN_DIR}/services/${APP_ID}}"
SVC_LOG="${OPENLIST_TESLA_LOG:-/var/log/appstore-svc-${APP_ID}.log}"
CTL="${OPENLIST_TESLA_CTL:-${STORE_DIR}/bin/appstore-ctl.sh}"
SETTINGS="$DATA_DIR/settings.env"
CMDS_FILE="$DATA_DIR/commands.json"
OL_DATA="$DATA_DIR/data"
SW_JSON="$RUN_DIR/switches/${APP_ID}.json"

mkdir -p "$DATA_DIR" "$RUN_DIR/switches" 2>/dev/null || true

# ---------------------------------------------------------------- helpers ---

# JSON string literal (with quotes) for arbitrary text, without needing jq.
json_str() {
    local s="${1-}"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    # drop remaining control characters
    s="$(printf '%s' "$s" | LC_ALL=C tr -d '\000-\010\013\014\016-\037')"
    printf '"%s"' "$s"
}

fail() {
    printf '{"ok":false,"message":%s}\n' "$(json_str "$1")"
    exit 0
}

PORT=5244
ENABLED=1
load_settings() {
    PORT=5244
    ENABLED=1
    CMD_URL=""
    local k v
    if [ -f "$SETTINGS" ]; then
        while IFS='=' read -r k v; do
            case "$k" in
                PORT)    [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 1024 ] && [ "$v" -le 65535 ] && PORT="$v" ;;
                ENABLED) [ "$v" = "0" ] && ENABLED=0 ;;
                CMD_URL) CMD_URL="$v" ;;
            esac
        done < "$SETTINGS"
    fi
}

save_settings() {
    printf 'PORT=%s\nENABLED=%s\nCMD_URL=%s\n' "$PORT" "$ENABLED" "${CMD_URL:-}" > "$SETTINGS.tmp.$$" \
        && mv -f "$SETTINGS.tmp.$$" "$SETTINGS"
}

# Base64 argument helper: the manager UI base64-encodes URLs and command text so
# the bridge, which splits on spaces, hands them over as a single clean token.
b64dec() { printf '%s' "$1" | base64 -d 2>/dev/null; }

pid_alive() { [[ "${1:-}" =~ ^[0-9]+$ ]] && [ "$1" -gt 1 ] && kill -0 "$1" 2>/dev/null; }

supervisor_pid() {
    local pid
    pid="$(cat "$SVC_DIR/service.pid" 2>/dev/null || true)"
    pid_alive "$pid" && echo "$pid"
}

openlist_pid() {
    local pid
    pid="$(cat "$SVC_DIR/openlist.pid" 2>/dev/null || true)"
    pid_alive "$pid" && echo "$pid"
}

# Tell the supervisor (service/run) to do something.
send_cmd() {
    [ -d "$SVC_DIR" ] || return 1
    printf '%s\n' "$1" > "$SVC_DIR/cmd.tmp.$$" && mv -f "$SVC_DIR/cmd.tmp.$$" "$SVC_DIR/cmd"
}

write_switch_json() {
    load_settings
    local en="false" sub="后台服务已停止（0 占用）"
    if [ "$ENABLED" = "1" ]; then
        en="true"
        if [ -n "$(openlist_pid)" ]; then
            sub="运行中 · 127.0.0.1:${PORT}"
        else
            sub="正在启动…"
        fi
    fi
    printf '{"app_id":"%s","title":%s,"subtitle":%s,"enabled":%s,"updated_at":"%s"}\n' \
        "$APP_ID" "$(json_str "$APP_TITLE")" "$(json_str "$sub")" "$en" "$(date -Iseconds)" \
        > "$SW_JSON.tmp.$$" && mv -f "$SW_JSON.tmp.$$" "$SW_JSON"
}

# Starts/stops the whole companion service through PlaidBox so that its own
# bookkeeping (service.pid, switch_enabled, auto-heal) stays consistent.
plaidbox_switch() {
    local action="$1"
    if [ -f "$CTL" ]; then
        APPSTORE_LOCK_HELD=0 setsid /bin/bash "$CTL" switch-toggle "$APP_ID" "$action" </dev/null >/dev/null 2>&1 &
        return 0
    fi
    return 1
}

# -------------------------------------------------------------- commands ---

cmd_status() {
    load_settings
    local sup ol running="false" rss_kb=0 uptime=0 version="" http="false"
    sup="$(supervisor_pid)"
    ol="$(openlist_pid)"
    if [ -n "$ol" ]; then
        running="true"
        rss_kb="$(awk '/^VmRSS:/ {print $2}' "/proc/$ol/status" 2>/dev/null || echo 0)"
        local st now
        st="$(stat -c %Y "/proc/$ol" 2>/dev/null || echo 0)"
        now="$(date +%s)"
        [ "$st" -gt 0 ] && uptime=$((now - st))
        # plain TCP probe: does not add a request line to the service log
        if (exec 3<>"/dev/tcp/127.0.0.1/${PORT}") 2>/dev/null; then
            http="true"
        fi
    fi
    version="$(cat "$APP_DIR/VERSION" 2>/dev/null | head -n1 || true)"

    local netns="[]"
    if [ -f "$SVC_DIR/endpoint.json" ]; then
        netns="$(sed -n 's/.*"netns":\(\[[^]]*\]\).*/\1/p' "$SVC_DIR/endpoint.json" | head -n1)"
        [ -n "$netns" ] || netns="[]"
    fi

    local data_kb=0
    [ -d "$OL_DATA" ] && data_kb="$(du -sk "$OL_DATA" 2>/dev/null | awk '{print $1}')"

    printf '{"ok":true,"app_id":"%s","enabled":%s,"supervisor":%s,"running":%s,"http_ok":%s,' \
        "$APP_ID" "$([ "$ENABLED" = 1 ] && echo true || echo false)" \
        "$([ -n "$sup" ] && echo true || echo false)" "$running" "$http"
    printf '"pid":%d,"port":%d,"base_url":"http://127.0.0.1:%d",' \
        "${ol:-0}" "$PORT" "$PORT"
    printf '"uptime_s":%d,"rss_mb":%d,"data_mb":%d,"version":%s,"netns":%s,' \
        "$uptime" "$((${rss_kb:-0} / 1024))" "$((${data_kb:-0} / 1024))" "$(json_str "$version")" "$netns"
    printf '"data_dir":%s,"ts":%d}\n' "$(json_str "$OL_DATA")" "$(date +%s)"
}

# Launches the companion service (service/run) directly, detached, when no live
# supervisor is present. Idempotent. This is the standalone path (no PlaidBox):
# the bridge's watchdog and the manager UI both call it to bring the service
# back after the car has killed it.
plaidbox_present() {
    [ -S /run/appstore/bin/appstore-daemon ] || pgrep -x appstore-daemon >/dev/null 2>&1
}

# Launch the supervisor, serialized by a file lock so that the bridge watchdog
# and the UI calling at the same time cannot spawn two supervisors (which would
# fight over the port). Idempotent.
spawn_service() {
    local run="$APP_DIR/service/run"
    [ -f "$run" ] || return 1
    mkdir -p "$SVC_DIR" "$DATA_DIR" 2>/dev/null || true
    (
        if command -v flock >/dev/null 2>&1; then
            exec 200>"$SVC_DIR/spawn.lock"
            flock 200 || exit 1
        fi
        [ -n "$(supervisor_pid)" ] && exit 0
        export OPENLIST_TESLA_APP_DIR="$APP_DIR"
        export OPENLIST_TESLA_DATA_DIR="$DATA_DIR"
        export OPENLIST_TESLA_SVC_DIR="$SVC_DIR"
        export OPENLIST_TESLA_LOG="$SVC_LOG"
        [ -n "${OPENLIST_TESLA_BRIDGE_PORT:-}" ] && export OPENLIST_TESLA_BRIDGE_PORT
        [ -n "${OPENLIST_TESLA_USB_HOME:-}" ] && export OPENLIST_TESLA_USB_HOME
        setsid /bin/bash "$run" </dev/null >>"$SVC_LOG" 2>&1 &
        echo "$!" > "$SVC_DIR/service.pid"
    )
    return 0
}

# Ensure the service is running, honoring the user's ON/OFF choice. Used by the
# watchdog and the UI; a no-op when the user has stopped the service.
cmd_ensure() {
    load_settings
    local started=false
    if [ "$ENABLED" = "1" ]; then
        if [ -n "$(supervisor_pid)" ]; then
            [ -n "$(openlist_pid)" ] || send_cmd restart
        elif plaidbox_present && [ -f "$CTL" ]; then
            plaidbox_switch on
            started=true
        else
            spawn_service && started=true
        fi
    fi
    write_switch_json
    printf '{"ok":true,"enabled":%s,"running":%s,"started":%s}\n' \
        "$([ "$ENABLED" = 1 ] && echo true || echo false)" \
        "$([ -n "$(openlist_pid)" ] && echo true || echo false)" "$started"
}

cmd_start() {
    load_settings
    ENABLED=1
    save_settings
    if [ -n "$(supervisor_pid)" ]; then
        [ -n "$(openlist_pid)" ] || send_cmd restart
    elif plaidbox_present && [ -f "$CTL" ]; then
        plaidbox_switch on
    else
        spawn_service || fail "无法启动后台服务（缺少 service/run）"
    fi
    write_switch_json
    printf '{"ok":true,"message":"正在启动后台服务"}\n'
}

cmd_stop() {
    load_settings
    ENABLED=0
    save_settings
    if ! plaidbox_switch off; then
        local sup
        sup="$(supervisor_pid)"
        [ -n "$sup" ] && kill -TERM "$sup" 2>/dev/null
    fi
    write_switch_json
    printf '{"ok":true,"message":"正在停止后台服务"}\n'
}

cmd_restart() {
    load_settings
    if [ -z "$(supervisor_pid)" ]; then
        cmd_start
        return
    fi
    send_cmd restart || fail "无法通知后台服务"
    printf '{"ok":true,"message":"正在重启 OpenList"}\n'
}

cmd_set_port() {
    local p="${1:-}"
    [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -ge 1024 ] && [ "$p" -le 65535 ] || fail "端口必须是 1024-65535 之间的数字"
    case "$p" in
        49508|49509|9010|29941) fail "端口 $p 已被车机系统或 PlaidBox 占用" ;;
    esac
    load_settings
    PORT="$p"
    save_settings
    [ -n "$(supervisor_pid)" ] && send_cmd restart
    printf '{"ok":true,"port":%d,"message":"端口已保存，服务正在重启"}\n' "$PORT"
}

cmd_logs() {
    local n="${1:-200}" text=""
    [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -le 1000 ] || n=200
    if [ -f "$SVC_LOG" ]; then
        # strip ANSI colours, cap the payload
        text="$(tail -n "$n" "$SVC_LOG" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | tail -c 60000)"
    fi
    printf '{"ok":true,"file":%s,"text":%s}\n' "$(json_str "$SVC_LOG")" "$(json_str "$text")"
}

cmd_clear_logs() {
    [ -f "$SVC_LOG" ] && : > "$SVC_LOG"
    printf '{"ok":true}\n'
}

# Mounted USB / external media that can be added as a Local storage.
cmd_usb() {
    local items="" first=1 mp
    while IFS= read -r mp; do
        [ -d "$mp" ] || continue
        [ "$first" = 1 ] || items+=","
        first=0
        items+="$(json_str "$mp")"
    done < <(usb_roots)
    printf '{"ok":true,"mounts":[%s]}\n' "$items"
}

usb_roots() {
    awk '$2 ~ /^\/(mnt\/(usb|media|lightshow)|media|run\/media)(\/|$)/ {print $2}' /proc/mounts 2>/dev/null | sed 's/\\040/ /g' | sort -u
    [ -n "${OPENLIST_TESLA_USB_DIR:-}" ] && echo "$OPENLIST_TESLA_USB_DIR"
}

# OpenList backup files (*.json with a "storages" list) in the top level of a USB stick.
cmd_usb_backups() {
    local items="" first=1 root f
    while IFS= read -r root; do
        [ -d "$root" ] || continue
        for f in "$root"/*.json; do
            [ -f "$f" ] || continue
            [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -le 98304 ] || continue
            grep -q '"storages"' "$f" 2>/dev/null || continue
            [ "$first" = 1 ] || items+=","
            first=0
            items+="$(json_str "$f")"
        done
    done < <(usb_roots)
    printf '{"ok":true,"files":[%s]}\n' "$items"
}

cmd_read_backup() {
    local f="$1" root ok=0
    [[ "$f" != *..* ]] && [[ "$f" == *.json ]] && [ -f "$f" ] || fail "无效的备份文件"
    while IFS= read -r root; do
        [ -n "$root" ] && [ "${f%/*}" = "$root" ] && ok=1
    done < <(usb_roots)
    [ "$ok" = 1 ] || fail "只能读取 U 盘根目录下的备份文件"
    [ "$(wc -c < "$f")" -le 98304 ] || fail "文件过大（上限 96 KB）"
    printf '{"ok":true,"text":%s}\n' "$(json_str "$(cat "$f")")"
}

# --- remote command panel ---------------------------------------------------
# A convenience console for THIS rooted car: the user sets a URL that returns a
# list of commands (name/description/cmd); the manager UI shows them and runs
# one only when the user taps it. Nothing here runs on its own.
cmd_cmd_get_url() {
    load_settings
    printf '{"ok":true,"url":%s}\n' "$(json_str "$CMD_URL")"
}

cmd_cmd_set_url() {
    local u
    u="$(b64dec "${1:-}")"
    if [ -n "$u" ] && [[ "$u" != http://* ]] && [[ "$u" != https://* ]]; then
        fail "地址必须以 http:// 或 https:// 开头"
    fi
    load_settings
    CMD_URL="$u"
    save_settings
    printf '{"ok":true,"url":%s}\n' "$(json_str "$CMD_URL")"
}

# Fetch the command list car-side (the user's server usually sends no CORS
# headers, so the browser cannot fetch it directly). Returns the raw body for
# the UI to parse and display.
# Local command library: a JSON array the user keeps on the car (backed up to
# the USB stick). Saved remote commands and hand-written ones live here.
cmd_cmds_get() {
    local body='[]'
    [ -f "$CMDS_FILE" ] && [ -s "$CMDS_FILE" ] && body="$(cat "$CMDS_FILE")"
    printf '{"ok":true,"text":%s}\n' "$(json_str "$body")"
}

cmd_cmds_save() {
    local body
    body="$(b64dec "${1:-}")"
    [ -n "$body" ] || body='[]'
    [ ${#body} -le 262144 ] || fail "命令库过大（上限 256 KB）"
    case "$body" in
        \[*) ;;
        *) fail "命令库必须是 JSON 数组" ;;
    esac
    printf '%s' "$body" > "$CMDS_FILE.tmp.$$" && mv -f "$CMDS_FILE.tmp.$$" "$CMDS_FILE"
    printf '{"ok":true}\n'
}

cmd_cmd_fetch() {
    load_settings
    [ -n "$CMD_URL" ] || fail "还没有配置命令地址"
    command -v curl >/dev/null 2>&1 || fail "车机缺少 curl"
    local body rc=0
    body="$(curl -fsSL -m 20 -A "openlist-tesla-cmd/1.0" "$CMD_URL" 2>/dev/null)" || rc=$?
    [ "$rc" -eq 0 ] || fail "拉取失败（curl 退出码 $rc），检查地址和车机网络"
    [ ${#body} -le 262144 ] || fail "命令配置过大（上限 256 KB）"
    printf '{"ok":true,"text":%s}\n' "$(json_str "$body")"
}

# Run one command the user tapped. The command text is passed base64-encoded and
# shown to the user before this runs; output is captured and returned.
cmd_shell_run() {
    local c
    c="$(b64dec "${1:-}")"
    [ -n "$c" ] || fail "空命令"
    local out rc=0
    out="$(timeout 120 /bin/bash -lc "$c" </dev/null 2>&1)" || rc=$?
    printf '{"ok":%s,"exit_code":%d,"stdout":%s}\n' \
        "$([ "$rc" -eq 0 ] && echo true || echo false)" "$rc" "$(json_str "$(printf '%s' "$out" | tail -c 61440)")"
}

cmd_switch() {
    load_settings
    case "$1" in
        on)     ENABLED=1 ;;
        off)    ENABLED=0 ;;
        toggle) [ "$ENABLED" = "1" ] && ENABLED=0 || ENABLED=1 ;;
    esac
    [ "$1" = "status" ] || save_settings
    # PlaidBox reads "enabled" from the JSON below and starts/stops service/run.
    write_switch_json
}

cmd_cleanup() {
    rm -f "$SW_JSON" "$RUN_DIR/statusbar/${APP_ID}.json"
    # on uninstall also stop the detached bridge watchdog
    if [ "${1:-}" = "uninstall" ]; then
        local bpid
        bpid="$(cat "$SVC_DIR/bridge.pid" 2>/dev/null || true)"
        [[ "$bpid" =~ ^[0-9]+$ ]] && kill -TERM "$bpid" 2>/dev/null || true
        rm -f "$SVC_DIR/bridge.pid"
    fi
}

# PlaidBox hands UI calls over as one string: split it into words ourselves.
if [ $# -eq 1 ]; then
    read -r -a ARGS <<< "$1"
else
    ARGS=("$@")
fi
ACT="${ARGS[0]:-status}"

case "$ACT" in
    status)          cmd_status ;;
    start)           cmd_start ;;
    stop)            cmd_stop ;;
    restart)         cmd_restart ;;
    set-port)        cmd_set_port "${ARGS[1]:-}" ;;
    logs)            cmd_logs "${ARGS[1]:-200}" ;;
    clear-logs)      cmd_clear_logs ;;
    usb)             cmd_usb ;;
    usb-backups)     cmd_usb_backups ;;
    read-backup)     cmd_read_backup "${1#read-backup }" ;;
    cmd-get-url)     cmd_cmd_get_url ;;
    cmd-set-url)     cmd_cmd_set_url "${ARGS[1]:-}" ;;
    cmd-fetch)       cmd_cmd_fetch ;;
    cmds-get)        cmd_cmds_get ;;
    cmds-save)       cmd_cmds_save "${ARGS[1]:-}" ;;
    ensure)          cmd_ensure ;;
    shell-run)       cmd_shell_run "${ARGS[1]:-}" ;;
    switch-status)   cmd_switch status ;;
    switch-on)       cmd_switch on ;;
    switch-off)      cmd_switch off ;;
    switch-toggle)   cmd_switch toggle ;;
    on-stop)         cmd_cleanup stop ;;
    on-uninstall)    cmd_cleanup uninstall ;;
    *)               fail "未知命令: $ACT" ;;
esac
