#!/bin/zsh
# App Store screenshots from the 6.9" simulator, at native size. Nothing is recorded or deleted.
#   scripts/dev/cj-build.sh run zsh storeshot.zsh <out-prefix> "<t1> <t2> ..." <launch args...>
# Times are seconds after the 3D world is on screen (or after launch with STORE_SCENE=0, for plain pages).
set -u
SIM="${STORE_SIM:-iPhone 17 Pro Max}"
DD="${CJ_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/CycleJames-agents}"
APP="$DD/Build/Products/Debug-iphonesimulator/CycleJames.app"
BID=com.jamesbrowne.cyclejames
prefix="$1"; times=(${=2}); shift 2
UDID=$(xcrun simctl list devices available | grep -F "    $SIM (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
[[ -n "$UDID" ]] || { echo "no simulator named $SIM"; exit 1; }
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || xcrun simctl boot "$UDID"
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 >/dev/null 2>&1
xcrun simctl install "$UDID" "$APP" || exit 1
xcrun simctl terminate "$UDID" "$BID" >/dev/null 2>&1
xcrun simctl spawn "$UDID" defaults write "$BID" cyclejames_hasOnboarded -bool YES
xcrun simctl spawn "$UDID" defaults write "$BID" cyclejames_ftp -int 240
DATA=$(xcrun simctl get_app_container "$UDID" "$BID" data)
mkdir -p "$DATA/tmp"; : > "$DATA/tmp/cj_scene_timing.txt"
xcrun simctl launch "$UDID" "$BID" "$@" >/dev/null || exit 1
w=0
if [[ "${STORE_SCENE:-1}" == 1 ]]; then
  while [[ ! -s "$DATA/tmp/cj_scene_timing.txt" && $w -lt 200 ]]; do sleep 1; w=$((w+1)); done
fi
t0=$(date +%s)
for t in $times; do
  while (( $(date +%s) - t0 < t )); do sleep 1; done
  xcrun simctl io "$UDID" screenshot "${prefix}_${t}.png" >/dev/null 2>&1 && echo "+${t}s ${prefix:t}_${t}.png"
done
xcrun simctl terminate "$UDID" "$BID" >/dev/null 2>&1
echo "world after ~${w}s: $(cut -c1-22 "$DATA/tmp/cj_scene_timing.txt" 2>/dev/null)  load $(uptime | sed -E 's/.*load averages: ([0-9.]+).*/\1/')"
