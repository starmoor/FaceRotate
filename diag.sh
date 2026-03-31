#!/bin/zsh
# FaceRotate 真机诊断与控制脚本：
#   bash diag.sh                # 触发并打印 SpringBoard 内存运行快照 + Darwin 状态位
#   bash diag.sh --probe        # 主动触发 TrueDepth / 注视感知探测后再打印快照
#   bash diag.sh --logs         # 拉取 facerotate.log
#   bash diag.sh --debug on|off # 远程开关 debugLog 并触发热重载
set -e

SSH="${PHONE_SSH:-$HOME/MyProjects/iOS/tools/phone-ssh.py}"

case "$1" in
  --debug)
    VAL="${2:-on}"
    if [[ "$VAL" == "on" || "$VAL" == "1" ]]; then BOOL_VAL="true"; else BOOL_VAL="false"; fi
    python3 "$SSH" execl "
PLIST=/var/mobile/Library/Preferences/com.starmoor.facerotate.plist
[ -f \"\$PLIST\" ] || plutil -create binary1 \"\$PLIST\"
plutil -replace debugLog -bool $BOOL_VAL \"\$PLIST\"
NOTIFY=\$(command -v notifyctl || command -v notifyutil || true)
[ -n \"\$NOTIFY\" ] && \"\$NOTIFY\" -p com.starmoor.facerotate.prefschanged
echo 'debugLog set to $BOOL_VAL and reloaded.'
"
    exit 0
    ;;
  --logs)
    printf '=== [FaceRotate] file log ===\n'
    python3 "$SSH" execl '
if [ -f /tmp/facerotate.log ]; then
  tail -n 80 /tmp/facerotate.log
else
  echo "(no log file yet; enable with --debug on)"
fi
'
    exit 0
    ;;
  --probe)
    python3 "$SSH" execl '
NOTIFY=$(command -v notifyctl || command -v notifyutil || true)
[ -n "$NOTIFY" ] && "$NOTIFY" -p com.starmoor.facerotate.statusreq 2>/dev/null || true
sleep 0.5
'
    ;;
esac

printf '=== 1. Darwin Telemetry ===\n'
python3 "$SSH" execl '
NOTIFY=$(command -v notifyctl || command -v notifyutil || true)
if [ -n "$NOTIFY" ]; then
  "$NOTIFY" -g com.starmoor.facerotate.state 2>/dev/null || echo "state: (unavailable)"
  "$NOTIFY" -g com.starmoor.facerotate.sample 2>/dev/null || echo "sample: (unavailable)"
else
  echo "(missing notifyctl/notifyutil on device)"
fi
'

printf '\n=== 2. SpringBoard Runtime Snapshot ===\n'
python3 "$SSH" execl '
NOTIFY=$(command -v notifyctl || command -v notifyutil || true)
if [ -z "$NOTIFY" ]; then
  echo "(missing notifyctl/notifyutil on device)"
  exit 0
fi
rm -f /tmp/facerotate_diag.json /private/tmp/facerotate_diag.json 2>/dev/null || true
"$NOTIFY" -p com.starmoor.facerotate.diag 2>/dev/null || true
sleep 0.4
FOUND=0
for p in /tmp/facerotate_diag.json /private/tmp/facerotate_diag.json; do
  if [ -f "$p" ]; then
    echo "--- $p ---"
    cat "$p"
    FOUND=1
    break
  fi
done
if [ "$FOUND" -eq 0 ]; then
  echo "(no snapshot written: SpringBoard may not have FaceRotate.dylib injected)"
fi
'
