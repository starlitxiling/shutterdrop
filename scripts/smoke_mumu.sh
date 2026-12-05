#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APK_PATH="${1:-app/build/app/outputs/flutter-apk/app-release.apk}"
OUT_DIR="${OUT_DIR:-app/build/mumu_smoke}"
ADB_SERIAL="${ADB_SERIAL:-}"

if [[ ! -f "$APK_PATH" ]]; then
  echo "ERROR: APK not found: $APK_PATH" >&2
  exit 1
fi

if [[ -z "$ADB_SERIAL" ]]; then
  ADB_SERIAL="$(adb devices | awk '/^127\.0\.0\.1:1638[0-9]+\tdevice$/ { print $1; exit }')"
  if [[ -z "$ADB_SERIAL" ]]; then
    ADB_SERIAL="$(adb devices | awk 'NR>1 && $2=="device" { print $1; exit }')"
  fi
fi

if [[ -z "$ADB_SERIAL" ]]; then
  echo "ERROR: No running Android emulator/device found in 'adb devices'." >&2
  exit 1
fi

ABILIST="$(adb -s "$ADB_SERIAL" shell getprop ro.product.cpu.abilist | tr -d '\r\n')"
if [[ "$ABILIST" != *"arm64-v8a"* ]]; then
  echo "ERROR: Device $ADB_SERIAL ABI list '$ABILIST' does not support arm64-v8a." >&2
  exit 1
fi

mkdir -p "$OUT_DIR"

cleanup() {
  adb -s "$ADB_SERIAL" forward --remove tcp:18788 >/dev/null 2>&1 || true
  adb -s "$ADB_SERIAL" shell rm -f /sdcard/window_dump.xml >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "==> MuMu Release Smoke Test on $ADB_SERIAL (ABI: $ABILIST)"
echo "    APK: $APK_PATH"
echo "    Screenshots: $OUT_DIR"

adb -s "$ADB_SERIAL" logcat -c
adb -s "$ADB_SERIAL" shell rm -f /sdcard/DCIM/ShutterDrop/DSC_0406_BKP_graded.png || true
adb -s "$ADB_SERIAL" uninstall dev.shutterdrop.app >/dev/null 2>&1 || true
adb -s "$ADB_SERIAL" install -r "$APK_PATH"
adb -s "$ADB_SERIAL" shell am force-stop dev.shutterdrop.app || true
adb -s "$ADB_SERIAL" shell am start -W -n dev.shutterdrop.app/.MainActivity >/dev/null
sleep 2

APP_PID="$(adb -s "$ADB_SERIAL" shell pidof dev.shutterdrop.app | tr -d '\r\n')"
if [[ -z "$APP_PID" ]]; then
  echo "ERROR: dev.shutterdrop.app failed to stay running after cold launch." >&2
  exit 1
fi
echo "  1/7 Cold launch OK (PID: $APP_PID)"

python3 - "$ADB_SERIAL" "$OUT_DIR" <<'PYEOF'
import os
import re
import subprocess
import sys
import time
import urllib.request
import xml.etree.ElementTree as ET

serial = sys.argv[1]
out_dir = sys.argv[2]

def adb(*args, check=True):
    cmd = ["adb", "-s", serial, *args]
    res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and res.returncode != 0:
        raise RuntimeError(f"adb {' '.join(args)} failed: {res.stderr.decode(errors='ignore')}")
    return res

def screencap(filename):
    res = adb("exec-out", "screencap", "-p")
    path = os.path.join(out_dir, filename)
    with open(path, "wb") as f:
        f.write(res.stdout)
    return path

def dump_xml():
    adb("shell", "uiautomator dump /sdcard/window_dump.xml >/dev/null")
    res = adb("shell", "cat /sdcard/window_dump.xml")
    return res.stdout.decode("utf-8", errors="replace")

def parse_bounds(b):
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", b or "")
    if not m:
        return None
    x1, y1, x2, y2 = map(int, m.groups())
    return x1, y1, x2, y2, (x1 + x2) // 2, (y1 + y2) // 2

def find_node(pattern, min_y=40, max_y=1240, min_height=10, clickable_only=False):
    xml_text = dump_xml()
    root = ET.fromstring(xml_text)
    for node in root.iter("node"):
        if clickable_only and node.attrib.get("clickable") != "true":
            continue
        desc = node.attrib.get("content-desc", "")
        text = node.attrib.get("text", "")
        combined = f"{desc}\n{text}".strip()
        if re.search(pattern, combined):
            parsed = parse_bounds(node.attrib.get("bounds", ""))
            if parsed is None:
                continue
            x1, y1, x2, y2, cx, cy = parsed
            if (x2 - x1) >= 10 and (y2 - y1) >= min_height and min_y <= cy <= max_y:
                return (cx, cy, combined, xml_text)
    return None

def tap(cx, cy, wait_s=0.8):
    adb("shell", "input", "tap", str(cx), str(cy))
    time.sleep(wait_s)

def swipe(x1, y1, x2, y2, duration_ms=300, wait_s=0.6):
    adb("shell", "input", "swipe", str(x1), str(y1), str(x2), str(y2), str(duration_ms))
    time.sleep(wait_s)

def scroll_and_tap(pattern, direction="down", max_swipes=6, wait_after_s=1.0, min_y=60, max_y=1220, swipe_area=(360, 1000, 360, 300), clickable_only=False):
    for _ in range(max_swipes + 1):
        hit = find_node(pattern, min_y=min_y, max_y=max_y, clickable_only=clickable_only)
        if hit:
            cx, cy, _, _ = hit
            tap(cx, cy, wait_s=wait_after_s)
            return hit
        sx1, sy1, sx2, sy2 = swipe_area
        if direction == "down":
            swipe(sx1, sy1, sx2, sy2)
        else:
            swipe(sx2, sy2, sx1, sy1)
    raise RuntimeError(f"Could not locate UI node matching: {pattern}")

def find_tile_checkbox(pattern, min_y=120, max_y=1150):
    xml_text = dump_xml()
    root = ET.fromstring(xml_text)
    parent_map = {child: parent for parent in root.iter() for child in parent}
    for node in root.iter("node"):
        desc = node.attrib.get("content-desc", "")
        text = node.attrib.get("text", "")
        combined = f"{desc}\n{text}".strip()
        if not re.search(pattern, combined):
            continue
        parsed = parse_bounds(node.attrib.get("bounds", ""))
        if parsed is None:
            continue
        x1, y1, x2, y2, cx, cy = parsed
        if not (min_y <= cy <= max_y):
            continue
        # Walk up to the enclosing gallery tile container (tall enough to include top-left checkbox)
        tile_node = node
        tile_bounds = parsed
        cur = node
        while cur in parent_map:
            parent = parent_map[cur]
            pb = parse_bounds(parent.attrib.get("bounds", ""))
            if pb is not None:
                pw = pb[2] - pb[0]
                ph = pb[3] - pb[1]
                if 100 <= pw <= 420 and 100 <= ph <= 500:
                    tile_node = parent
                    tile_bounds = pb
                    if ph >= 140:
                        break
            cur = parent
        tx1, ty1, tx2, ty2, tcx, tcy = tile_bounds
        # Prefer an explicit clickable child in the top-left quadrant of the tile
        for sub in tile_node.iter("node"):
            if sub is tile_node or sub.attrib.get("clickable") != "true":
                continue
            sb = parse_bounds(sub.attrib.get("bounds", ""))
            if sb is None:
                continue
            sx1, sy1, sx2, sy2, scx, scy = sb
            if sx1 >= tx1 - 4 and sy1 >= ty1 - 4 and scx <= tx1 + (tx2 - tx1) * 0.45 and scy <= ty1 + (ty2 - ty1) * 0.45:
                return (scx, scy, tile_bounds)
        # Fallback: top-left 40dp corner tap zone inside the tile
        return (tx1 + 28, ty1 + 28, tile_bounds)
    return None

screencap("01_launch.png")

# Step 1b: Verify Hero Connect primary CTA and 1-tap hotspot shortcut are visible on cold launch
if not find_node(r"下载照片", min_y=120, max_y=1150):
    raise RuntimeError("Expected primary 1-tap '下载照片' CTA on Hero Connect screen")
if not find_node(r"相机热点", min_y=120, max_y=1150):
    raise RuntimeError("Expected 1-tap hotspot config row on Hero Connect screen")

# Step 2: Simulated Power-Off Wakeup -> Gallery + Checkbox Multi-Select (without popup!)
scroll_and_tap(r"模拟关机唤醒", direction="down", max_swipes=3, wait_after_s=2.0, max_y=1150)
if not find_node(r"Nikon NIKON Z 5", min_y=0, max_y=200):
    raise RuntimeError("Expected Nikon NIKON Z 5 badge after simulated power-off wakeup")
if not find_node(r"多选", min_y=60, max_y=360):
    raise RuntimeError("Expected '多选' toggle pill on Gallery toolbar")
screencap("02_gallery.png")

cb_hit = find_tile_checkbox(r"DSC_0406_BKP\.JPG")
if not cb_hit:
    raise RuntimeError("Could not locate gallery tile checkbox for DSC_0406_BKP.JPG")
cb_x, cb_y, _ = cb_hit
tap(cb_x, cb_y, wait_s=0.9)
if not find_node(r"已选\s*1\s*项", min_y=700, max_y=1280):
    raise RuntimeError("Expected selection bar '已选 1 项' after tapping gallery checkbox")
if find_node(r"画框水印", min_y=120, max_y=1220):
    raise RuntimeError("Tapping gallery checkbox unexpectedly opened MediaPreviewDialog")
screencap("02b_gallery_selected.png")

# Clear selection cleanly via '清空' before opening single-tap preview
scroll_and_tap(r"^清空$", direction="down", max_swipes=0, wait_after_s=0.8, min_y=700, max_y=1280, clickable_only=True)
if find_node(r"已选\s*1\s*项", min_y=700, max_y=1280):
    raise RuntimeError("Expected selection bar to dismiss after tapping '清空'")
print("  2/7 Simulated power-off wakeup -> Gallery & checkbox multi-select OK")

# Step 3: Gallery -> Preview (default no-watermark -> Nikon Official -> Master LUT -> MediaStore export)
scroll_and_tap(r"DSC_0406_BKP\.JPG", direction="down", max_swipes=2, wait_after_s=1.5, max_y=1150)
if not find_node(r"无水印", min_y=200, max_y=1150):
    raise RuntimeError("Expected '无水印' watermark option in MediaPreviewDialog")
scroll_and_tap(r"尼康官方", direction="down", max_swipes=2, wait_after_s=1.0, min_y=200, max_y=1150)
screencap("03_nikon_watermark.png")
scroll_and_tap(r"大师·拍景", direction="down", max_swipes=2, wait_after_s=0.6)
scroll_and_tap(r"王家卫\s*·\s*港风霓虹", direction="down", max_swipes=2, wait_after_s=1.2)
screencap("03b_master_lut.png")
if not find_node(r"扫码送路人", min_y=600, max_y=1280):
    raise RuntimeError("Expected pinned '扫码送路人' CTA visible without scrolling on preview")
scroll_and_tap(r"导出成片", direction="down", max_swipes=0, wait_after_s=2.0, min_y=600, max_y=1280)

stat_res = adb("shell", "stat -c %s /sdcard/DCIM/ShutterDrop/DSC_0406_BKP_graded.png", check=True)
exported_bytes = int(stat_res.stdout.decode().strip())
if exported_bytes <= 1000:
    raise RuntimeError(f"Exported image unexpectedly small: {exported_bytes} B")
print(f"  3/7 Nikon Official watermark + Master LUT + pinned CTA MediaStore export OK (/sdcard/DCIM/ShutterDrop/DSC_0406_BKP_graded.png, {exported_bytes} B)")

# Step 4: Dismiss preview dialog -> Guest Drop (5G default UI -> switch to LAN -> Real embedded HTTP server)
adb("shell", "input", "keyevent", "4")
time.sleep(0.9)
scroll_and_tap(r"送图", direction="up", max_swipes=0, wait_after_s=1.0, min_y=1140, max_y=1280, clickable_only=True)
if not find_node(r"5G\s*扫码快传", min_y=100, max_y=1150):
    raise RuntimeError("Expected default '5G 扫码快传' mode on Guest Drop screen")
if not find_node(r"内置\s*5G\s*临时快传", min_y=100, max_y=1150):
    raise RuntimeError("Expected zero-config '内置 5G 临时快传' status badge on Guest Drop screen")
screencap("04a_guest_drop_5g.png")

scroll_and_tap(r"离线热点直传", direction="down", max_swipes=1, wait_after_s=0.9, min_y=100, max_y=1150)
scroll_and_tap(r"生成取图码", direction="down", max_swipes=2, wait_after_s=1.5, max_y=1150, clickable_only=True)

drop_path = None
for _ in range(10):
    xml_text = dump_xml()
    m = re.search(r"(http://[^\s\"'<>]+(/drop/[A-Za-z0-9]+))", xml_text)
    if m:
        drop_path = m.group(2)
        break
    time.sleep(0.6)
screencap("04_guest_drop_qr.png")
if not drop_path:
    raise RuntimeError("Could not find live /drop/<token> URL in Guest Drop QR screen")
if not find_node(r"调整滤镜或重新生成取图码", min_y=120, max_y=1280):
    raise RuntimeError("Expected collapsed '调整滤镜或重新生成取图码' tile below active Guest Drop QR card")

adb("forward", "tcp:18788", "tcp:8788")
head_req = urllib.request.Request(f"http://127.0.0.1:18788{drop_path}", method="HEAD")
with urllib.request.urlopen(head_req, timeout=5) as head_resp:
    if head_resp.status != 200:
        raise RuntimeError(f"Expected HTTP 200 for HEAD {drop_path}, got {head_resp.status}")

with urllib.request.urlopen(f"http://127.0.0.1:18788{drop_path}", timeout=5) as resp:
    if resp.status != 200:
        raise RuntimeError(f"Expected HTTP 200 for {drop_path}, got {resp.status}")
    html = resp.read().decode("utf-8", errors="replace")
if "ShutterDrop 现场取图" not in html:
    raise RuntimeError("Guest Drop HTML missing expected title 'ShutterDrop 现场取图'")

img_match = re.search(rf"({re.escape(drop_path)}/file/[^\s\"'<>?]+)", html)
if not img_match:
    raise RuntimeError("Could not locate image download link inside Guest Drop HTML")
img_path = img_match.group(1)

img_head_req = urllib.request.Request(f"http://127.0.0.1:18788{img_path}", method="HEAD")
with urllib.request.urlopen(img_head_req, timeout=5) as img_head_resp:
    if img_head_resp.status != 200:
        raise RuntimeError(f"Expected HTTP 200 for HEAD {img_path}, got {img_head_resp.status}")

with urllib.request.urlopen(f"http://127.0.0.1:18788{img_path}", timeout=5) as resp:
    ctype = resp.headers.get("Content-Type", "")
    img_bytes = resp.read()
    if resp.status != 200 or "image/" not in ctype or len(img_bytes) <= 1000:
        raise RuntimeError(f"Unexpected Guest Drop image response: status={resp.status}, ctype={ctype}, size={len(img_bytes)}")
print(f"  4/7 Guest Drop 5G default + LAN HTTP server (HEAD/GET) OK ({drop_path}, {ctype}, {len(img_bytes)} B)")

# Step 5: Transfers & Companion sheets (via AppBar utility buttons)
scroll_and_tap(r"传输队列", direction="up", max_swipes=0, wait_after_s=0.9, min_y=0, max_y=220)
screencap("05_transfers.png")
adb("shell", "input", "keyevent", "4")
time.sleep(0.7)

scroll_and_tap(r"蓝牙伴侣", direction="up", max_swipes=0, wait_after_s=0.9, min_y=0, max_y=220)
if not find_node(r"定位与时间同步", min_y=80, max_y=1280):
    raise RuntimeError("Expected '定位与时间同步' card inside Companion sheet")
screencap("06_companion.png")
adb("shell", "input", "keyevent", "4")
time.sleep(0.7)
print("  5/7 Transfers & Companion sheets OK")

# Step 6: Connect tab -> Remote Sleep notice + Camera QR / Hotspot Pairing sheet check
scroll_and_tap(r"连接", direction="up", max_swipes=0, wait_after_s=0.8, min_y=1140, max_y=1280)
scroll_and_tap(r"^远程休眠$", direction="up", max_swipes=5, wait_after_s=1.2, min_y=60, max_y=1150, clickable_only=True)
if not find_node(r"未连接相机", min_y=0, max_y=200):
    raise RuntimeError("Expected '未连接相机' badge after Remote Sleep")
if not find_node(r"已发送远程休眠指令", min_y=120, max_y=1150):
    raise RuntimeError("Expected calm Remote Sleep confirmation notice on Hero card after Remote Sleep")
screencap("07_after_sleep.png")
scroll_and_tap(r"相机二维码\s*/\s*热点配网", direction="down", max_swipes=3, wait_after_s=0.9, min_y=120, max_y=1150)
if not find_node(r"连接并记住此相机", min_y=120, max_y=1240):
    raise RuntimeError("Expected '连接并记住此相机' CTA inside CameraQrScanSheet")
screencap("08_qr_sheet.png")
adb("shell", "input", "keyevent", "4")
time.sleep(0.6)
print("  6/7 Remote Sleep notice & Camera QR / Hotspot Pairing sheet OK")
PYEOF

BAD_LOGS="$(adb -s "$ADB_SERIAL" logcat -d | grep -i -E "FATAL EXCEPTION|E AndroidRuntime|E/AndroidRuntime|UnsatisfiedLinkError|NoClassDefFoundError|MissingPluginException|E/flutter|E flutter|EXCEPTION CAUGHT BY" || true)"
if [[ -n "$BAD_LOGS" ]]; then
  echo "ERROR: Fatal/Flutter errors detected in logcat:" >&2
  echo "$BAD_LOGS" >&2
  exit 1
fi
echo "  7/7 Logcat audit PASSED (0 fatal/plugin/Flutter errors)"
echo "==> MuMu Release Smoke Test PASSED!"
