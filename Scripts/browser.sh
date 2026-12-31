#!/bin/bash
# Opt-in per-user Native Messaging host. No login item, listener or browser restart script.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
action="${1:-help}"
target="${2:-chrome}"
base="$HOME/Library/Application Support"
bridge="$base/Luodian/Browser"
name=local.nibble.bridge
case "$target" in
  chrome)    profile="$base/Google/Chrome" ;;
  chromium)  profile="$base/Chromium" ;;
  dia)       profile="$base/Dia/User Data" ;;
  /*)        profile="$target" ;;
  *) echo '请选择 chrome、chromium、dia 或浏览器用户数据根目录的完整路径。' >&2; exit 2 ;;
esac
dir="$profile/NativeMessagingHosts"
file="$dir/$name.json"
host="$bridge/NibbleBridge"
if [[ -e "$file" || -L "$file" ]]; then
  [[ ! -L "$file" && "$(plutil -extract path raw "$file")" == "$host" ]] || {
    echo "已有不同的连接配置，未修改 $file" >&2; exit 1;
  }
fi
case "$action" in
  install)
    app="${NIBBLE_APP_PATH:-$(pwd -P)/Nibble.app}"
    if [[ "$app" != /* || ! -x "$app/Contents/MacOS/Nibble" || ! -f Browser/Chrome/manifest.json ]] ||
       [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != local.chenruizi.Luodian ]]; then
      echo '未找到 Nibble。请指定 NIBBLE_APP_PATH=/Applications/Nibble.app 或先执行 bash Scripts/build.sh。' >&2
      exit 1
    fi
    [[ ! -L "$bridge" && ! -L "$dir" && ! -L "$bridge/channel" && ! -L "$bridge/application" ]] || exit 1
    mkdir -p "$bridge" "$dir"
    chmod 700 "$bridge"
    tmp="$(mktemp -d "$bridge/build.XXXXXXXX")"
    trap 'rm -rf -- "$tmp"' EXIT
    swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx14.0" Browser/Host/main.swift -o "$tmp/NibbleBridge"
    codesign --force --sign - "$tmp/NibbleBridge"
    chmod 700 "$tmp/NibbleBridge"
    mv "$tmp/NibbleBridge" "$host"
    if [[ ! -f "$bridge/channel" ]]; then uuidgen > "$bridge/channel"; fi
    printf '%s\n' "$app" > "$tmp/application"
    mv "$tmp/application" "$bridge/application"
    config="$tmp/config.plist"
    plutil -create xml1 "$config"
    plutil -insert name -string "$name" "$config"
    plutil -insert description -string 'Nibble for macOS' "$config"
    plutil -insert path -string "$host" "$config"
    plutil -insert type -string stdio "$config"
    plutil -insert allowed_origins -array "$config"
    plutil -insert allowed_origins.0 -string 'chrome-extension://algiahdmicglfchgckhoahhphmlopaoe/' "$config"
    plutil -convert json -o "$tmp/host.json" "$config"
    mv "$tmp/host.json" "$file"
    printf '%s\n' "$file" > "$bridge/registry-$(printf '%s' "$file" | shasum -a 256 | cut -c1-16)"
    printf '已安装当前用户的连接。重启 Nibble 后，在浏览器扩展页选择「加载已解压的扩展程序」。\n%s\n' "$(pwd -P)/Browser/Chrome"
    ;;
  remove)
    rm -f -- "$file" "$bridge/registry-$(printf '%s' "$file" | shasum -a 256 | cut -c1-16)"
    if ! compgen -G "$bridge/registry-*" > /dev/null; then
      rm -f -- "$host" "$bridge/channel" "$bridge/application"
      rmdir "$bridge" 2>/dev/null || true
    fi
    printf '已移除连接。请从浏览器删除扩展，并重启 Nibble。\n'
    ;;
  *) echo 'bash Scripts/browser.sh install|remove [chrome|chromium|dia|/absolute/user-data-dir]'; exit 2 ;;
esac
