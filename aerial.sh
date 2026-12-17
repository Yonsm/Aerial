#!/usr/bin/env bash
# Aerial 交互式安装与配置脚本
# 用法：./aerial.sh [apk路径或URL]（不传则默认在线下载官方最新标准版）
set -euo pipefail

BASE_DIR=$([[ -f "$0" ]] && (cd "$(dirname "$0")" && pwd) || pwd)
KS="$HOME/.android/release.jks" KS_PASS="android" KS_ALIAS="key0"
DEFAULT_URLS=(
  "https://aerial.qust.me/download/aerial-standard.apk"
  "https://github.com/pengchujin/aerial-tv/releases/latest/download/aerial-standard.apk"
)
SERIAL="" URL="" PKG="app.orchard.tv" FWD_PORT="" PHONE_SKIP=0 IS_XIAOMI=""
TMP=$(mktemp -d "${TMPDIR:-/tmp}/aerial.XXXXXX")
STATE="$TMP/state.json"

trap 'rm -rf "$TMP"; [[ -n "$FWD_PORT" ]] && adb_run forward --remove "tcp:$FWD_PORT" >/dev/null 2>&1 || true' EXIT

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

append_secure_setting() {
  local key=$1 val=$2 cur
  cur=$(adb_run shell settings get secure "$key" 2>/dev/null | tr -d '\r')
  case "$cur" in
    *"$val"*) ;;
    ""|null) adb_run shell settings put secure "$key" "$val" >/dev/null 2>&1 || true ;;
    *) adb_run shell settings put secure "$key" "${cur}:${val}" >/dev/null 2>&1 || true ;;
  esac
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

is_xiaomi_tv() {
  if [[ -z "$IS_XIAOMI" ]]; then
    local p
    p=$(adb_run shell 'echo "$(getprop ro.product.manufacturer) $(getprop ro.product.brand) $(getprop ro.product.model)"' 2>/dev/null | tr -d '\r' | tr '[:upper:]' '[:lower:]')
    if [[ "$p" =~ (xiaomi|redmi|mitv) ]] || [[ -n "$(adb_run shell pm path com.mitv.tvhome 2>/dev/null | tr -d '\r')" ]]; then
      IS_XIAOMI=1
    else
      IS_XIAOMI=0
    fi
  fi
  ((IS_XIAOMI))
}

apk_version_code() {
  command -v python3 >/dev/null || return 0
  python3 - "$1" <<'PY' 2>/dev/null || true
import io, json, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    with zipfile.ZipFile(io.BytesIO(z.read("assets/aerial-dm/31.dm"))) as dm:
        print(json.loads(dm.read("manifest.json")).get("versionCode", ""))
PY
}

repackage_apk() {
  local in_apk=$1 new_pkg=$2 out_apk="$TMP/repacked.apk" d bt
  for d in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk"; do
    [[ -n "$d" ]] || continue
    bt=$(ls -1d "$d"/build-tools/*/ 2>/dev/null | sort -V | tail -n 1 || true)
    [[ -n "$bt" ]] && export PATH="$bt:$PATH" && break
  done
  need apktool zipalign apksigner python3
  [[ -f "$KS" ]] || need keytool

  echo "==> 解包、改为 $new_pkg 并关闭更新检查"
  apktool d -f -p "$TMP/fw" -o "$TMP/src" "$in_apk" >/dev/null
  python3 - "$TMP/src" "$new_pkg" <<'PY'
import glob, os, re, sys
root, target = sys.argv[1], sys.argv[2]
mf = os.path.join(root, "AndroidManifest.xml")
xml = open(mf, encoding="utf-8").read()
m_pkg = re.search(r'\bpackage="([^"]+)"', xml)
if not m_pkg:
    sys.exit("AndroidManifest.xml 缺少 package 属性")
orig = m_pkg.group(1)

xml = re.sub(r'(android:name=")(\.[^"]+")', lambda m: f"{m.group(1)}{orig}{m.group(2)}", xml)
xml = re.sub(rf'(\bpackage="){re.escape(orig)}"', rf'\g<1>{target}"', xml, count=1)
xml = re.sub(rf'(android:authorities="){re.escape(orig)}(?=[."])', rf'\g<1>{target}', xml)
# AndroidX 动态广播接收器权限声明（<permission>/<uses-permission>）必须随包名重命名，否则 targetSdk>=34 启动即崩溃
xml = xml.replace(f'"{orig}.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"', f'"{target}.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"')
open(mf, "w", encoding="utf-8").write(xml)

for rel in ("res/xml/revival_account.xml", "res/xml/revival_sync.xml"):
    p = os.path.join(root, rel)
    if os.path.isfile(p):
        s = open(p, encoding="utf-8").read().replace(f'"{orig}"', f'"{target}"')
        open(p, "w", encoding="utf-8").write(s)

files = glob.glob(os.path.join(root, "smali*", "app/orchard/tv/update/Updates.smali"))
if not files:
    for smali_dir in glob.glob(os.path.join(root, "smali*")):
        for dirpath, _, fns in os.walk(smali_dir):
            for fn in fns:
                if not fn.endswith(".smali"):
                    continue
                p = os.path.join(dirpath, fn)
                s = open(p, encoding="utf-8", errors="ignore").read()
                if '"AerialUpdates"' in s and '"https://aerial.qust.me/download/aerial-standard.apk"' in s:
                    files.append(p)
if not files:
    sys.exit("未找到 Updates.smali（含混淆类），请检查 APK 结构")

pat_plain = re.compile(r'(\.method[^\n]*\bcheckIfStale(?:\$default)?\([^\n]*\)V).*?\.end method', re.S)
pat_void = re.compile(r'(\.method[^\n]*\([^\n]*\)V).*?\.end method', re.S)
stub = r'\1\n    .locals 0\n\n    return-void\n.end method'
triggers = ('"forced"', '"network"', '"control center"', '"home"')

for p in files:
    src = open(p, encoding="utf-8").read()
    new, n = pat_plain.subn(stub, src)
    if n == 0:
        matched = [0]
        def repl(m):
            if all(t in m.group(0) for t in triggers):
                matched[0] += 1
                return m.group(1) + '\n    .locals 0\n\n    return-void\n.end method'
            return m.group(0)
        new, n = pat_void.sub(repl, src), matched[0]
    if n == 0:
        sys.exit("未匹配到更新检查方法（checkIfStale），请检查上游是否改名")
    open(p, "w", encoding="utf-8").write(new)
PY

  if [[ ! -f "$KS" ]]; then
    mkdir -p "$(dirname "$KS")"
    echo "==> 自动生成签名密钥：${KS}（alias=${KS_ALIAS}）"
    keytool -genkeypair -keystore "$KS" -storepass "$KS_PASS" -keypass "$KS_PASS" \
      -alias "$KS_ALIAS" -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Aerial" >/dev/null 2>&1
  fi

  echo "==> 重打包并签名"
  apktool b -p "$TMP/fw" -o "$TMP/raw.apk" "$TMP/src" >/dev/null
  zipalign -p -f 4 "$TMP/raw.apk" "$TMP/aligned.apk"
  apksigner sign --ks "$KS" --ks-key-alias "$KS_ALIAS" \
    --ks-pass "pass:$KS_PASS" --key-pass "pass:$KS_PASS" --out "$out_apk" "$TMP/aligned.apk"
  rm -f "${out_apk}.idsig"
  apksigner verify "$out_apk" >/dev/null 2>&1 || die "APK 签名校验失败"
  APK="$out_apk" PKG="$new_pkg"
}

grant_permissions() {
  local listener="$PKG/app.orchard.tv.guard.RevivalListener" cur
  cur=$(adb_run shell settings get secure enabled_notification_listeners 2>/dev/null | tr -d '\r')
  if [[ "$cur" == *"$listener"* ]] \
     && adb_run shell dumpsys package "$PKG" 2>/dev/null | grep -F "WRITE_SECURE_SETTINGS: granted=true" >/dev/null \
     && adb_run shell appops get "$PKG" SYSTEM_ALERT_WINDOW 2>/dev/null | grep -F "allow" >/dev/null; then
    echo "    [grant_permissions] 权限已就绪，跳过"
    return 0
  fi
  adb_run shell "pm grant '$PKG' android.permission.ACCESS_FINE_LOCATION; pm grant '$PKG' android.permission.WRITE_SECURE_SETTINGS; for op in SYSTEM_ALERT_WINDOW WRITE_SETTINGS REQUEST_INSTALL_PACKAGES GET_USAGE_STATS android:get_usage_stats ACCESS_RESTRICTED_SETTINGS APP_AUTO_START APP_ASSOC_START AUTO_START ASSOC_START; do appops set '$PKG' \"\$op\" allow; done; cmd notification allow_listener '$listener'" >/dev/null 2>&1 || true
  append_secure_setting enabled_notification_listeners "$listener"
  echo "    [grant_permissions] 已授予 ADB 系统与通知监听权限"
}

setup_home() {
  local guard="$PKG/app.orchard.tv.guard.HomeGuardService" home_now cur enabled changed=0
  if [[ -z "$(adb_run shell pidof "$PKG" 2>/dev/null | tr -d '\r')" ]]; then
    adb_run shell am start -W -n "$PKG/app.orchard.tv.MainActivity" >/dev/null 2>&1 || die "启动 Aerial 失败"
    changed=1
  fi
  if ! adb_run shell dumpsys package "$PKG" 2>/dev/null | grep -F "status=speed" >/dev/null; then
    adb_run shell cmd package compile -m speed -f "$PKG" >/dev/null 2>&1 || true
    changed=1
  fi
  home_now=$(adb_run shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME -c android.intent.category.DEFAULT 2>/dev/null | tail -n 1 | tr -d '\r')
  if [[ "$home_now" != "$PKG"/* ]] && ! is_xiaomi_tv; then
    adb_run shell cmd role add-role-holder --user 0 android.app.role.HOME "$PKG" >/dev/null 2>&1 \
      || adb_run shell cmd package set-home-activity --user 0 "$PKG/app.orchard.tv.MainActivity" >/dev/null 2>&1 || true
    home_now=$(adb_run shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME -c android.intent.category.DEFAULT 2>/dev/null | tail -n 1 | tr -d '\r')
    [[ "$home_now" == "$PKG"/* ]] && changed=1
  fi
  if [[ "$home_now" == "$PKG"/* ]]; then
    ((changed)) && echo "    [setup_home] 已启动并设为默认桌面（${home_now}）" || echo "    [setup_home] 默认桌面与预编译已就绪，跳过"
    return 0
  fi
  cur=$(adb_run shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  enabled=$(adb_run shell settings get secure accessibility_enabled 2>/dev/null | tr -d '\r')
  if [[ "$cur" != *"$guard"* || "$enabled" != "1" ]]; then
    append_secure_setting enabled_accessibility_services "$guard"
    adb_run shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
    changed=1
  fi
  ((changed)) && echo "    [setup_home] 已启动并开启 Home Guard 无障碍接管" || echo "    [setup_home] Home Guard 与预编译已就绪，跳过"
}

refine_config() {
  adb_run shell am broadcast -f 0x00000020 -a app.orchard.tv.CONFIG -n "$PKG/app.orchard.tv.guard.ConfigReceiver" \
    --ez one_row_home false --ez home_plate false --ez large_clock true --ez show_all_names true --es effects lite >/dev/null
  echo "    [refine_config] 已完成布局与动效设置"
}

try_phone() {
  local input=$1 url
  [[ -n "$input" ]] || return 1
  if [[ "$input" =~ ^https?:// ]]; then
    url="${input%/}"
  else
    [[ -n "$FWD_PORT" ]] || FWD_PORT=$(adb_run forward tcp:0 tcp:8790 | tr -d '\r')
    url="http://localhost:$FWD_PORT/${input#/}"
    url="${url%/}"
  fi
  curl -fsS --connect-timeout 5 "$url/api/state" -o "$STATE" 2>/dev/null || return 1
  URL="$url"
}

scan_screen() {
  command -v swift >/dev/null || return 0
  adb_run exec-out screencap -p >"$TMP/screen.png" 2>/dev/null && [[ -s "$TMP/screen.png" ]] || return 0
  swift - "$TMP/screen.png" 2>/dev/null <<'SWIFT' || true
import Foundation
import ImageIO
import Vision

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let qr = VNDetectBarcodesRequest()
let txt = VNRecognizeTextRequest()
txt.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
try? VNImageRequestHandler(url: url).perform([qr, txt])
for o in qr.results ?? [] {
    if let s = o.payloadStringValue { print("QR:\(s)") }
}
var w = 0.0, h = 0.0
if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
   let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
   let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
   let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue {
    w = pw; h = ph
}
for o in txt.results ?? [] {
    guard let s = o.topCandidates(1).first?.string else { continue }
    print("TXT:\(s)")
    if w > 0 && h > 0 && (s.contains("个性化") || s.contains("個人化") || s.localizedCaseInsensitiveContains("personalize")) {
        let b = o.boundingBox
        print("TAP:\(Int(b.midX * w)) \(Int((1.0 - b.midY) * h))")
    }
}
SWIFT
}

extract_token() {
  grep -oE ':8790/[a-z0-9]{8}' | head -n 1 | cut -d/ -f2 || true
}

read_token_priv() {
  adb_run shell "run-as '$PKG' cat shared_prefs/phone_page.xml 2>/dev/null || su -c 'cat /data/data/$PKG/shared_prefs/phone_page.xml' 2>/dev/null" 2>/dev/null | sed -n 's/.*name="token">\([a-z0-9]\{8\}\)<.*/\1/p' | head -n 1 || true
}

scan_ui_xml() {
  adb_run shell "(uiautomator dump /data/local/tmp/ui.xml >/dev/null 2>&1 || uiautomator dump /data/local/tmp/ui.xml >/dev/null 2>&1) && cat /data/local/tmp/ui.xml; rm -f /data/local/tmp/ui.xml" 2>/dev/null | python3 -c '
import re, sys, xml.etree.ElementTree as ET
s = sys.stdin.read()
m = re.search(r":8790/[a-z0-9]{8}", s)
if m:
    print("UI:" + m.group(0))
try:
    for el in ET.fromstring(s).iter("node"):
        t = (el.attrib.get("text") or "") + " " + (el.attrib.get("content-desc") or "")
        if any(k in t.lower() for k in ("个性化", "個人化", "personalize")):
            b = re.findall(r"\d+", el.attrib.get("bounds", ""))
            if len(b) == 4:
                x1, y1, x2, y2 = map(int, b)
                print(f"TAP:{(x1 + x2) // 2} {(y1 + y2) // 2}")
                break
except Exception:
    pass
'
}

scan_ui() {
  local out
  out=$(scan_ui_xml || true)
  if [[ -n "$out" ]]; then
    printf '%s\n' "$out"
    return 0
  fi
  scan_screen
}

detect_token() {
  local tok=""
  tok=$(read_token_priv)
  [[ -z "$tok" ]] && tok=$(scan_ui | extract_token)
  printf '%s' "$tok"
}

probe_ui() {
  local scan
  scan=$(scan_ui)
  UI_TOK=$(printf '%s\n' "$scan" | extract_token)
  UI_TAP=$(printf '%s\n' "$scan" | sed -n 's/^TAP://p' | head -n 1)
}

auto_connect_phone() {
  local tok="" pill="" wait_boot="" UI_TOK="" UI_TAP=""
  tok=$(read_token_priv)
  try_phone "$tok" && { echo "    已自动识别并连接手机管理页（token=${tok}）"; return 0; }

  echo "    正在通过 ADB 自动打开「个性化」获取连接..."

  wait_boot="sleep 0.5; "
  [[ -z "$(adb_run shell pidof "$PKG" 2>/dev/null | tr -d '\r')" ]] && wait_boot="sleep 1.5; "
  # 先按两次 DPAD_UP(19) 将焦点移出应用磁贴到顶栏，再用 KEYCODE_MENU(82) 直接呼出控制中心，
  # 既避免落在应用磁贴上时触发应用上下文菜单，也避免右上角画中画/浮窗遮挡 StatusPill
  adb_run shell "am start -W -n '$PKG/app.orchard.tv.MainActivity' >/dev/null 2>&1; ${wait_boot}input keyevent 19; sleep 0.15; input keyevent 19; sleep 0.15; input keyevent 82; sleep 0.6" >/dev/null 2>&1 || true

  probe_ui
  if [[ -z "$UI_TOK" && -z "$UI_TAP" ]]; then
    adb_run shell "input keyevent 82; sleep 0.6" >/dev/null 2>&1 || true
    probe_ui
  fi
  if [[ -z "$UI_TOK" && -z "$UI_TAP" ]]; then
    # 兜底：依据 HomeScreen.kt 布局点击右上角 StatusPill（end=78dp, top=45dp）
    pill=$(adb_run shell "wm size; wm density" 2>/dev/null | python3 -c '
import re, sys
s = sys.stdin.read()
wm = re.findall(r"(\d+)x(\d+)", s)
dm = re.findall(r"density:\s*(\d+)", s)
w = int(wm[-1][0]) if wm else 1920
d = int(dm[-1]) if dm else 320
print(f"{w - 78 * d // 160} {45 * d // 160}")
')
    adb_run shell "input tap $pill; sleep 0.8" >/dev/null 2>&1 || true
    probe_ui
  fi
  tok="$UI_TOK"
  if [[ -z "$tok" && -n "$UI_TAP" ]]; then
    adb_run shell "input tap $UI_TAP; sleep 0.7" >/dev/null 2>&1 || true
    tok=$(scan_ui | extract_token)
  fi

  adb_run shell "input keyevent 4; input keyevent 4" >/dev/null 2>&1 || true
  if try_phone "$tok"; then
    echo "    已自动获取并连接手机管理页（token=${tok}）"
    return 0
  fi
  return 1
}

ensure_phone() {
  [[ -n "$URL" ]] && return 0
  ((PHONE_SKIP)) && return 1
  need curl python3
  auto_connect_phone && return 0
  local tok input
  echo ""
  echo "未能自动获取手机管理页连接：请确认电视亮屏并在「个性化」页面显示二维码。"
  while true; do
    ask "打开后直接回车自动识别，或手动输入 URL/token（输入 s 跳过）: " input
    input=$(trim "$input")
    if [[ "$input" == [Ss] ]]; then PHONE_SKIP=1; return 1; fi
    if [[ -z "$input" ]]; then
      tok=$(detect_token)
      try_phone "$tok" && { echo "    已自动识别并连接手机管理页（token=${tok}）"; return 0; }
    else
      try_phone "$input" && return 0
    fi
    echo "    未识别或连接失败，请确认电视已打开「个性化」页面后重试，或输入 s 跳过。"
  done
}

remap_name() {
  ensure_phone || return 0
  local n
  n=$(python3 - "$STATE" "$URL" <<'PY'
import http.client, json, sys, urllib.parse

NAMES = {
    "com.gitvdemo.video": "爱奇艺果", "com.cibn.tv": "优酷酷喵", "com.xiaodianshi.tv.yst": "哔哩云视",
    "blbl.cat3399": "哔哩哔哩", "com.google.android.youtube.tv": "油管视频", "org.smarttube.stable": "智能油管",
    "com.fongmi.android.tv": "蜂蜜影视", "com.github.tvbox.osc": "宝盒影视", "com.github.tvbox.osc.tk": "宝盒影视",
    "com.sony.dtv.sonyselect": "索尼精选", "com.aios.osbot.tv": "小米龙虾",
}
d = json.load(open(sys.argv[1], encoding="utf-8"))
cur = {a["key"]: a.get("label", "") for a in d.get("apps", []) if not a.get("source")}
todo = [(k, v) for k, v in NAMES.items() if k in cur and cur[k] != v]
if not todo:
    print(0); sys.exit(0)
u = urllib.parse.urlparse(sys.argv[2])
conn = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=5)
path = u.path.rstrip("/") + "/api/app/name"
for k, v in todo:
    body = urllib.parse.urlencode({"app": k, "name": v})
    conn.request("POST", path, body=body, headers={"Content-Type": "application/x-www-form-urlencoded"})
    resp = conn.getresponse(); resp.read()
    if resp.will_close: conn.close()
conn.close()
print(len(todo))
PY
  )
  ((n)) && echo "    [remap_name] 已重命名 ${n} 个应用" || echo "    [remap_name] 应用名称均已是目标值，跳过"
}

remap_icon() {
  ensure_phone || return 0
  local n
  n=$(python3 - "$STATE" "$URL" <<'PY'
import http.client, json, sys, urllib.parse

ICONS = {
    "org.smarttube.stable": "com.google.android.youtube.tv",
    "blbl.cat3399": "com.xiaodianshi.tv.yst",
}
d = json.load(open(sys.argv[1], encoding="utf-8"))
cur = {a["key"]: a for a in d.get("apps", []) if not a.get("source")}
todo = [(k, v) for k, v in ICONS.items() if k in cur and cur[k].get("icon") == "own"]
if not todo:
    print(0); sys.exit(0)
u = urllib.parse.urlparse(sys.argv[2])
base = u.path.rstrip("/")
def call(method, path, body=None):
    c = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=20)
    hdr = {"Connection": "close"}
    if body is not None:
        hdr["Content-Type"] = "application/x-www-form-urlencoded"
    c.request(method, base + path, body=body, headers=hdr)
    resp = c.getresponse()
    data = resp.read()
    c.close()
    if resp.status != 200:
        return {}
    try:
        return json.loads(data or "{}")
    except ValueError:
        return {}

lib = call("GET", "/api/library/all")
choices = {a["app"]: a["choices"][0]["id"] for a in lib.get("apps", []) if a.get("choices")}
done = 0
for k, src in todo:
    cid = choices.get(src)
    if not cid: continue
    body = urllib.parse.urlencode({"app": k, "pick": "library", "from": src, "choice": cid})
    if call("POST", "/api/icon/pick", body).get("saved"):
        done += 1
print(done)
PY
  )
  ((n)) && echo "    [remap_icon] 已映射 ${n} 个应用图标" || echo "    [remap_icon] 应用图标均已就绪，跳过"
}

sort_order() {
  ensure_phone || return 0
  curl -fsS --connect-timeout 5 "$URL/api/state" -o "$STATE" 2>/dev/null || true
  local third n
  third=$(adb_run shell pm list packages -3 2>/dev/null | sed 's/^package://' | tr -d '\r' || true)
  n=$(python3 - "$STATE" "$third" "$URL" <<'PY'
import bisect, http.client, json, shutil, subprocess, sys, urllib.parse

HIDE = ("com.android.provision", "com.google.android.tv.remote.service")
PREF = [
    "net.yonsm.televe", "com.ktcp.video", "com.gitvdemo.video", "com.cibn.tv", "com.hunantv.license",
    "com.xiaodianshi.tv.yst", "blbl.cat3399", "com.fongmi.android.tv", "com.github.tvbox.osc",
    "com.github.tvbox.osc.tk", "com.quark.yun.tv", "com.amazing.cloudisk.tv", "net.yonsm.tukulu",
    "com.netflix.ninja", "com.google.android.youtube.tv", "org.smarttube.stable",
    "com.apple.atve.androidtv.appletv", "com.disney.disneyplus", "com.amazon.amazonvideo.livingroom",
    "com.hbo.hbonow", "com.spotify.tv.android", "com.mitv.mivideoplayer",
]
TAIL_TOOLS = [
    # 1. 智能助手 / 家居（小米前置）
    "com.xiaomi.voicecontrol", "com.xiaomi.smarthome.tv", "com.aios.osbot.tv",
    # 2. 电视 / 指南 / 播放器 / 相册
    "com.sony.dtv.tvx", "com.sony.dtv.tvxlauncher.programguide",
    "com.sony.dtv.smartmediaapp", "com.sony.dtv.osat.video", "com.sony.dtv.osat.music", "com.sony.dtv.osat.album",
    "com.sony.dtv.livingfit",
    "com.duokan.videodaily", "com.xiaomi.mitv.tvplayer", "com.xiaomi.mitv.mediaexplorer", "com.mitv.gallery",
    # 3. 系统工具（投屏 / 镜像 / 管家 / 生活定时）
    "screnmirroring.com", "com.sony.dtv.networkapp.wifidirect", "com.sony.dtv.airplayapp",
    "com.xiaomi.mitv.smartshare", "com.xiaomi.miplay", "com.xiaomi.mibox.cast", "com.xiaomi.mitv.tvmanager",
    "com.xiaomi.tweather", "com.xiaomi.mitv.calendar", "com.mitv.alarmcenter",
    # 4. 应用市场 / 助手 / 定时与系统辅助（应用中心紧邻电视设置之前）
    "com.sony.dangbeimarket", "com.sony.dtv.sonyselect", "com.sony.dtv.appassistant", "com.sony.dtv.timers",
    "com.xiaomi.mitv.appstore", "com.android.vending",
    "com.xiaomi.mitv.settings", "com.android.tv.settings", "com.android.settings",
    "com.sony.dtv.braviasyncmenu", "com.sony.dtv.mysony", "com.sony.dtv.smarthelp",
]

d = json.load(open(sys.argv[1], encoding="utf-8"))
home = list(dict.fromkeys(t["key"] for t in d.get("layout", {}).get("home", [])))
third = set(x for x in sys.argv[2].splitlines() if x)
labels = {a["key"]: (a.get("label") or a.get("name") or a["key"]) for a in d.get("apps", [])}

u = urllib.parse.urlparse(sys.argv[3])
conn = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=5)
path = u.path.rstrip("/") + "/api/layout"
def post(params):
    body = urllib.parse.urlencode(params)
    conn.request("POST", path, body=body, headers={"Content-Type": "application/x-www-form-urlencoded"})
    resp = conn.getresponse(); resp.read()
    if resp.will_close: conn.close()

for k in HIDE:
    if k in home:
        post({"op": "hide", "key": k})
        home.remove(k)
        print(f"    [sort_order] 已隐藏 {k}", file=sys.stderr)

home_set = set(home)
t1 = [k for k in PREF if k in home_set]
used = set(t1)
t4 = [k for k in TAIL_TOOLS if k in home_set and k not in used]
used.update(t4)
special = [k for k in home if k not in used and (k.startswith("input:") or k.startswith("folder:"))]
used.update(special)
t2 = [k for k in home if k not in used and k in third]
t3 = [k for k in home if k not in used and k not in third]

to_sort = t2 + t3
py_map = {}
if to_sort and shutil.which("swift"):
    swift_code = r'''
import Foundation
while let line = readLine() {
    let p = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
    let k = String(p[0]), raw = p.count > 1 ? String(p[1]) : k
    let m = NSMutableString(string: raw)
    CFStringTransform(m, nil, kCFStringTransformToLatin, false)
    CFStringTransform(m, nil, kCFStringTransformStripCombiningMarks, false)
    print("\(k)\t\((m as String).lowercased().trimmingCharacters(in: .whitespacesAndNewlines))")
}
'''
    inp = "\n".join(f"{k}\t{labels.get(k, k).replace(chr(10), ' ').replace(chr(13), ' ')}" for k in to_sort) + "\n"
    try:
        out = subprocess.check_output(["swift", "-e", swift_code], input=inp, text=True, stderr=subprocess.DEVNULL)
        py_map = dict(line.split("\t", 1) for line in out.splitlines() if "\t" in line)
    except Exception:
        pass

key_fn = lambda k: (py_map.get(k, labels.get(k, k).casefold()), k)
t2.sort(key=key_fn); t3.sort(key=key_fn)
want = t1 + t2 + t3 + special + t4

if home == want:
    conn.close(); print(0); sys.exit(0)

# 最长递增子序列（LIS）计算最小移动步数，避免无关磁贴来回跳动
pos = {k: i for i, k in enumerate(want)}
tails, tail_idx, prev = [], [], [-1] * len(home)
for i, k in enumerate(home):
    v = pos[k]
    lo = bisect.bisect_left(tails, v)
    if lo == len(tails): tails.append(v); tail_idx.append(i)
    else: tails[lo] = v; tail_idx[lo] = i
    if lo > 0: prev[i] = tail_idx[lo - 1]
lis, idx = set(), (tail_idx[-1] if tail_idx else -1)
while idx != -1:
    lis.add(home[idx]); idx = prev[idx]

cur, placed, moves = list(home), set(lis), []
for i, k in enumerate(want):
    if k in placed: continue
    nxt = next((want[j] for j in range(i + 1, len(want)) if want[j] in placed), None)
    f = cur.index(k)
    if nxt is not None:
        j = cur.index(nxt)
        tgt = cur[j] if f > j else (cur[j - 1] if f < j - 1 else None)
    else:
        tgt = cur[-1] if f < len(cur) - 1 else None
    if tgt is not None:
        moves.append((k, tgt))
        t_idx = cur.index(tgt)
        cur.pop(f)
        cur.insert(cur.index(tgt) + (1 if f < t_idx else 0), k)
    placed.add(k)

for k, tgt in moves:
    post({"op": "move", "key": k, "target": tgt})
conn.close()
print(len(moves))
PY
  )
  ((n)) && echo "    [sort_order] 已完成四段式排序（最小移动 ${n} 步）" || echo "    [sort_order] 主屏顺序已是目标排序，无需调整"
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

# 3. 确定目标包名（小米推荐改，其他设备默认不改；改包名即禁用更新）
TARGET_PKG="$PKG"
echo ""
echo "当前包名：${PKG}（修改包名后将自动禁用应用内更新检查）"
if is_xiaomi_tv; then
  ask_yn "检测到小米/红米电视，建议改为 com.ts.launcher 以规避系统限制，是否修改？" Y && TARGET_PKG="com.ts.launcher"
else
  if ask_yn "是否修改包名（不改可保留官方自动更新）？" N; then
    ask "请输入目标包名 [默认 com.ts.launcher]: " custom_pkg
    custom_pkg=$(trim "${custom_pkg:-com.ts.launcher}")
    [[ "$custom_pkg" =~ ^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$ ]] || die "包名格式无效：$custom_pkg"
    TARGET_PKG="$custom_pkg"
  fi
fi

# 4. 检查版本并安装 APK（相同版本跳过改包与安装）
APK_VER=$(apk_version_code "$APK")
PKG_DUMP=$(adb_run shell dumpsys package "$TARGET_PKG" 2>/dev/null || true)
CUR_VER=$(printf '%s\n' "$PKG_DUMP" | awk 'match($0, /versionCode=[0-9]+/) { print substr($0, RSTART + 12, RLENGTH - 12); exit }' || true)
FRESH=0; [[ -z "$CUR_VER" ]] && FRESH=1
echo ""
if [[ -n "$APK_VER" && "$APK_VER" == "$CUR_VER" ]]; then
  PKG="$TARGET_PKG"
  echo "==> ${SERIAL} 已安装相同版本（${PKG} versionCode=${CUR_VER}），跳过安装。"
else
  [[ "$TARGET_PKG" != "$PKG" ]] && repackage_apk "$APK" "$TARGET_PKG"
  echo "==> 正在安装到 ${SERIAL}（包名：${PKG}）..."
  INSTALL_OUT=$(adb_run install -r "$APK" 2>&1) || true
  if [[ "$INSTALL_OUT" == *INSTALL_FAILED_UPDATE_INCOMPATIBLE* ]]; then
    echo "    检测到已安装的 ${PKG} 签名不一致，无法直接覆盖。"
    if ask_yn "是否卸载旧版 ${PKG} 后重新安装（将清空旧数据）？" Y; then
      adb_run uninstall "$PKG" >/dev/null 2>&1 || true
      INSTALL_OUT=$(adb_run install "$APK" 2>&1) || true
      FRESH=1
    fi
  fi
  echo "$INSTALL_OUT"
  [[ "$INSTALL_OUT" == *Success* ]] || die "APK 安装失败"
fi

# 5. 可选清空数据恢复默认（初次安装、卸载重装或刚 clear 过则跳过）
if ((!FRESH)); then
  U0=$(printf '%s\n' "$PKG_DUMP" | grep -m1 'User 0:.*stopped=' || true)
  if [[ "$U0" != *notLaunched=true* ]] && ! [[ "$U0" == *stopped=true* && "$PKG_DUMP" != *"ACCESS_FINE_LOCATION: granted=true"* ]]; then
    echo ""
    if ask_yn "是否先执行 pm clear 清空 ${PKG} 数据以恢复出厂默认？" N; then
      adb_run shell pm clear "$PKG" >/dev/null
      echo "    已清空 ${PKG} 数据"
    fi
  fi
fi

# 6. 应用默认配置
STEPS=(
  "grant_permissions|授予悬浮窗、无障碍、通知监听等 ADB 权限（接管桌面必需）"
  "setup_home|启动 Aerial、AOT 预编译并设为默认桌面或开启 Home Guard"
  "refine_config|双排主屏、去玻璃底板、大时钟、全显名称、Lite 动效"
  "remap_name|将爱奇艺/优酷/B站/YouTube/SmartTube/蜂蜜/TVBox 等改为简短中文名"
  "remap_icon|将 SmartTube/Blbl 图标映射到官方 YouTube/哔哩哔哩图标库"
  "sort_order|隐藏无用系统项，按四段式与拼音顺序整理主屏"
)
echo ""
echo "默认配置包含："
for i in "${!STEPS[@]}"; do
  printf '  %d. %-17s — %s\n' "$((i + 1))" "${STEPS[$i]%%|*}" "${STEPS[$i]#*|}"
done
ask "是否一键应用全部默认配置？[Y(全部) / n(跳过) / s(逐项询问)]: " mode
mode=$(trim "$mode")

case "${mode:-Y}" in
  [Yy]|[Ss])
    for item in "${STEPS[@]}"; do
      fn=${item%%|*} desc=${item#*|}
      if [[ "${mode:-Y}" =~ ^[Yy]$ ]]; then
        "$fn"
      else
        echo ""; echo "${fn}：${desc}"
        ask_yn "是否执行 ${fn}？" Y && "$fn"
      fi
    done
    ;;
  *)
    echo "已跳过默认配置。"
    ;;
esac

echo ""
echo "==> 全部完成"
