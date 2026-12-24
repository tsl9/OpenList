#!/usr/bin/env bash
# Build OpenList for Tesla infotainment (PlaidBox L4 app: background service + manager UI).
#
#   tesla/build.sh            build binary, assemble the package, pack .tpkg.tar.gz
#   tesla/build.sh binary     only build tesla/app/openlist.server/bin/openlist
#   tesla/build.sh pack       only pack (binary must already exist)
#
# Environment:
#   FRONTEND_VERSION   OpenList-Frontend release to embed (default: matches VERSION file)
#   PLAIDBOX_SDK       path to PlaidBox sdk/tesla_app_sdk.py (cloned automatically if unset)
#   SIGN_KEY           optional ECDSA P-256 private key used to sign the package
#   OUT_DIR            output directory (default: tesla/out)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
APP_ID="openlist.server"
APP_DIR="$HERE/app/$APP_ID"
OUT_DIR="${OUT_DIR:-$HERE/out}"
CACHE_DIR="${CACHE_DIR:-$HERE/.cache}"

# shellcheck disable=SC1091
. "$HERE/VERSION"
FRONTEND_VERSION="${FRONTEND_VERSION:-$OPENLIST_FRONTEND_VERSION}"
FRONTEND_REPO="${FRONTEND_REPO:-OpenListTeam/OpenList-Frontend}"
PKG_VERSION="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$APP_DIR/tpkg.json" | head -n1)"

build_frontend() {
    if [ -f "$ROOT/public/dist/index.html" ] && [ "${FORCE_FRONTEND:-0}" != "1" ]; then
        echo "==> frontend already present in public/dist"
        return
    fi
    mkdir -p "$CACHE_DIR"
    local tgz="$CACHE_DIR/openlist-frontend-dist-${FRONTEND_VERSION}.tar.gz"
    if [ ! -s "$tgz" ]; then
        echo "==> downloading frontend ${FRONTEND_VERSION}"
        curl -fL --retry 3 -o "$tgz.part" \
            "https://github.com/${FRONTEND_REPO}/releases/download/${FRONTEND_VERSION}/openlist-frontend-dist-${FRONTEND_VERSION}.tar.gz"
        mv -f "$tgz.part" "$tgz"
    fi
    find "$ROOT/public/dist" -mindepth 1 ! -name README.md -delete
    tar -xzf "$tgz" -C "$ROOT/public/dist"
    prune_frontend
}

# The stock web UI embeds ~70 MB of assets. Most of that is optional viewers
# that make no sense on a car screen; dropping them only disables those
# previews (set KEEP_FULL_FRONTEND=1 to keep everything).
prune_frontend() {
    [ "${KEEP_FULL_FRONTEND:-0}" = "1" ] && return
    local d="$ROOT/public/dist"
    # code editor, diagram / formula / subtitle / HEIC renderers
    rm -rf "$d/static/monaco-editor" "$d/static/mermaid" "$d/static/katex" \
           "$d/static/libass-wasm" "$d/static/libheif"
    # bundles for pre-2020 browsers (the car runs Chromium 110+), PDF engine
    find "$d/assets" -type f \( -name '*-legacy-*' -o -name 'pdfium*' \) -delete
    echo "==> frontend pruned to $(du -sh "$d" | cut -f1)"
}

build_binary() {
    build_frontend
    local commit built
    commit="$(git -C "$ROOT" log --pretty=format:%h -1 2>/dev/null || echo unknown)"
    built="$(date +'%F %T %z')"
    local pkg="github.com/OpenListTeam/OpenList/v4/internal/conf"
    echo "==> building lean openlist ${OPENLIST_VERSION}-tesla.${PKG_VERSION} (-tags tesla, static, GOAMD64=v1)"
    mkdir -p "$APP_DIR/bin"
    # Tesla MCU2 (Intel Atom) has no AVX and the car ships an old glibc:
    # build fully static for the x86-64-v1 baseline.
    (cd "$ROOT" && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v1 \
        go build -trimpath -tags jsoniter,tesla \
        -ldflags "-w -s \
            -X '$pkg.BuiltAt=$built' \
            -X '$pkg.GitAuthor=The OpenList Projects Contributors <noreply@oplist.org>' \
            -X '$pkg.GitCommit=$commit' \
            -X '$pkg.Version=${OPENLIST_VERSION}-tesla.${PKG_VERSION}' \
            -X '$pkg.WebVersion=${FRONTEND_VERSION}'" \
        -o "$APP_DIR/bin/openlist" .)
    chmod 755 "$APP_DIR/bin/openlist"
    echo "${OPENLIST_VERSION}-tesla.${PKG_VERSION}" > "$APP_DIR/VERSION"
    if command -v readelf >/dev/null 2>&1 && readelf -l "$APP_DIR/bin/openlist" | grep -q "program interpreter"; then
        echo "ERROR: binary is not static" >&2
        exit 1
    fi
    ls -lh "$APP_DIR/bin/openlist"
}

find_sdk() {
    if [ -n "${PLAIDBOX_SDK:-}" ]; then
        echo "$PLAIDBOX_SDK"
        return
    fi
    local dir="$CACHE_DIR/PlaidBox"
    if [ ! -f "$dir/sdk/tesla_app_sdk.py" ]; then
        mkdir -p "$CACHE_DIR"
        git clone -q --depth 1 https://github.com/jiahao2333/PlaidBox "$dir" >&2
    fi
    echo "$dir/sdk/tesla_app_sdk.py"
}

pack() {
    [ -x "$APP_DIR/bin/openlist" ] || { echo "ERROR: run '$0 binary' first" >&2; exit 1; }
    local sdk stage
    sdk="$(find_sdk)"
    stage="$(mktemp -d)"
    trap 'rm -rf "$stage"' RETURN
    # Pack from a clean copy: the SDK normalises icons in place.
    cp -R "$APP_DIR" "$stage/$APP_ID"
    find "$stage/$APP_ID" -name '.gitkeep' -delete
    mkdir -p "$OUT_DIR"
    local args=(pack "$stage/$APP_ID" -o "$OUT_DIR")
    if [ -n "${SIGN_KEY:-}" ]; then args+=(--sign-key "$SIGN_KEY"); fi
    echo "==> packing with PlaidBox SDK"
    COPYFILE_DISABLE=1 python3 "$sdk" "${args[@]}"
    ls -lh "$OUT_DIR"
}

case "${1:-all}" in
    binary) build_binary ;;
    pack)   pack ;;
    all)    build_binary; pack ;;
    *)      echo "usage: $0 [all|binary|pack]" >&2; exit 2 ;;
esac
