#!/usr/bin/env bash
# Aerial 交互式安装与配置脚本
# 用法：./aerial.sh [apk路径或URL]（不传则默认在线下载官方最新标准版）
set -euo pipefail

BASE_DIR=$([[ -f "$0" ]] && (cd "$(dirname "$0")" && pwd) || pwd)
DEFAULT_URLS=(
  "https://aerial.qust.me/download/aerial-standard.apk"
  "https://github.com/pengchujin/aerial-tv/releases/latest/download/aerial-standard.apk"
)
SERIAL="" PKG="app.orchard.tv"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/aerial.XXXXXX")

trap 'rm -rf "$TMP"' EXIT

die()      { echo "错误：$*" >&2; exit 1; }
need()     { for c in "$@"; do command -v "$c" >/dev/null || die "缺少依赖：$c"; done; }
adb_run()  { if [[ -n "$SERIAL" ]]; then adb -s "$SERIAL" "$@"; else adb "$@"; fi; }
trim()     { local s=$1; s=${s#"${s%%[![:space:]]*}"}; printf '%s' "${s%"${s##*[![:space:]]}"}"; }
url_file() { local u=${1%%[?#]*}; local n=${u##*/}; printf '%s/%s' "$BASE_DIR" "${n:-aerial.apk}"; }
ask()      { if [[ -t 0 ]]; then read -r -p "$1" "$2"; else read -r -p "$1" "$2" </dev/tty; fi || die "已取消"; }

ask_yn() {
  local ans hint=$([[ "$2" == "Y" ]] && echo "Y/n" || echo "y/N")
  ask "$1 [$hint]: " ans
  ans=$(trim "$ans")
  [[ "${ans:-$2}" =~ ^[Yy]([Ee][Ss])?$ ]]
}

download_apk() {
  local out=$1 tmp="$TMP/dl.apk" u; shift
  need curl unzip
  for u in "$@"; do
    echo "==> 下载：$u"
    if curl -fL --progress-bar --connect-timeout 10 --speed-time 15 --speed-limit 1024 -o "$tmp" "$u" && unzip -tq "$tmp" >/dev/null 2>&1; then
      mkdir -p "$(dirname "$out")" && mv -f "$tmp" "$out" && return 0
    fi
    rm -f "$tmp"
  done
  die "APK 下载或校验失败"
}

choose_device() {
  local devs=() line i input
  while IFS= read -r line; do
    [[ "$line" =~ ^([^[:space:]]+)[[:space:]]+device$ ]] && devs+=("${BASH_REMATCH[1]}")
  done < <(adb devices | tr -d '\r')

  echo ""
  if ((${#devs[@]} == 0)); then
    ask "未检测到 ADB 设备，请输入电视 IP（默认端口 5555）: " input
    input=$(trim "$input")
    [[ -n "$input" ]] || die "未指定安装目标"
  elif ((${#devs[@]} == 1)); then
    ask "安装目标 [默认 ${devs[0]}，或输入新设备 IP]: " input
    input=$(trim "$input")
    [[ -z "$input" ]] && SERIAL="${devs[0]}"
  else
    echo "检测到多台 ADB 设备："
    for i in "${!devs[@]}"; do echo "  $((i + 1))) ${devs[$i]}"; done
    ask "请选择编号 [默认 1，或输入新设备 IP]: " input
    input=$(trim "$input")
    if [[ -z "$input" ]]; then
      SERIAL="${devs[0]}"
    elif [[ "$input" =~ ^[0-9]+$ ]]; then
      ((input >= 1 && input <= ${#devs[@]})) || die "无效的设备编号：$input"
      SERIAL="${devs[$((input - 1))]}"
    fi
  fi

  if [[ -z "$SERIAL" ]]; then
    [[ "$input" == *:* ]] || input="${input}:5555"
    adb connect "$input"
    SERIAL="$input"
  fi
  [[ "$(adb_run get-state 2>/dev/null | tr -d '\r')" == "device" ]] || die "无法连接设备：${SERIAL}（请检查网络、ADB 调试开关或电视端授权弹窗）"
  echo "    已选择设备：$SERIAL"
}

# ---- 主流程 ----
need adb

# 1. 获取 APK
CACHE=$(url_file "${DEFAULT_URLS[0]}")
SRC=${1:-}
if [[ -z "$SRC" ]]; then
  if [[ -s "$CACHE" ]]; then
    ask "APK 来源 [直接回车使用缓存 ${CACHE}，输入 r 重新下载，或输入本地路径/URL]: " SRC
  else
    ask "APK 来源（直接回车下载官方最新标准版，或输入本地路径/URL）: " SRC
  fi
fi
SRC=$(trim "$SRC")
SRC=${SRC#\"}; SRC=${SRC%\"}; SRC=${SRC#\'}; SRC=${SRC%\'}
SRC=${SRC/#\~/$HOME}
[[ ! -e "$SRC" && -e "${SRC//\\/}" ]] && SRC=${SRC//\\/}
if [[ -z "$SRC" && -s "$CACHE" ]]; then
  APK="$CACHE"
  echo "    使用本地缓存：${APK}"
elif [[ -z "$SRC" || "$SRC" == [Rr] ]]; then
  APK="$CACHE"
  download_apk "$APK" "${DEFAULT_URLS[@]}"
  echo "    已保存到：${APK}"
elif [[ "$SRC" =~ ^https?:// ]]; then
  APK=$(url_file "$SRC")
  download_apk "$APK" "$SRC"
  echo "    已保存到：${APK}"
else
  [[ -s "$SRC" ]] || die "找不到文件或文件为空：$SRC"
  APK="$SRC"
fi

# 2. 选择安装目标
choose_device

# 3. 安装 APK
echo ""
echo "==> 正在安装到 ${SERIAL}（包名：${PKG}）..."
INSTALL_OUT=$(adb_run install -r "$APK" 2>&1) || true
if [[ "$INSTALL_OUT" == *INSTALL_FAILED_UPDATE_INCOMPATIBLE* ]]; then
  echo "    检测到已安装的 ${PKG} 签名不一致，无法直接覆盖。"
  if ask_yn "是否卸载旧版 ${PKG} 后重新安装（将清空旧数据）？" Y; then
    adb_run uninstall "$PKG" >/dev/null 2>&1 || true
    INSTALL_OUT=$(adb_run install "$APK" 2>&1) || true
  fi
fi
echo "$INSTALL_OUT"
[[ "$INSTALL_OUT" == *Success* ]] || die "APK 安装失败"

echo ""
echo "==> 全部完成"
