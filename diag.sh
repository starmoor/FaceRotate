#!/bin/zsh
# FaceRotate 真机诊断与控制脚本：
#   bash diag.sh                # 触发并打印 SpringBoard 内存运行快照 + Darwin 状态位
#   bash diag.sh --probe        # 主动触发 TrueDepth / 注视感知探测后再打印快照
#   bash diag.sh --logs         # 拉取 facerotate.log 与最近 os_log
#   bash diag.sh --debug on|off # 远程开关 debugLog 并触发热重载
set -e

SSH="${PHONE_SSH:-$HOME/MyProjects/iOS/tools/phone-ssh.py}"

case "$1" in
  --debug)
    VAL="${2:-on}"
    if [[ "$VAL" == "on" || "$VAL" == "1" ]]; then BOOL_VAL="true"; else BOOL_VAL="false"; fi
    python3 "$SSH" execl "
defaults write com.starmoor.facerotate debugLog -bool $BOOL_VAL
notifyutil -p com.starmoor.facerotate.prefschanged
echo 'debugLog set to $BOOL_VAL and reloaded.'
"
    exit 0
    ;;
  --logs)
    echo "=== [FaceRotate] file log ==="
    python3 "$SSH" execl '
for p in /var/containers/Bundle/Application/.jbroot-*/tmp/facerotate.log /var/jb/tmp/facerotate.log /tmp/facerotate.log; do
  if [ -f "$p" ]; then
    echo "--- $p ---"
    tail -n 80 "$p"
  fi
done
'
    echo "\n=== [FaceRotate] recent os_log (5m) ==="
    python3 "$SSH" execl "log show --last 5m --predicate 'subsystem == \"com.starmoor.facerotate\"' --style compact 2>/dev/null | tail -n 60"
    exit 0
    ;;
  --probe)
    python3 "$SSH" execl "notifyutil -p com.starmoor.facerotate.statusreq 2>/dev/null || true; sleep 0.5"
    ;;
esac

echo "=== 1. Darwin Telemetry ==="
python3 "$SSH" execl '
notifyutil -g com.starmoor.facerotate.state 2>/dev/null || echo "state: (unavailable)"
notifyutil -g com.starmoor.facerotate.sample 2>/dev/null || echo "sample: (unavailable)"
'

echo "\n=== 2. SpringBoard Runtime Snapshot ==="
python3 "$SSH" execl '
for p in /tmp/facerotate_diag.json /var/jb/tmp/facerotate_diag.json /var/containers/Bundle/Application/.jbroot-*/tmp/facerotate_diag.json; do
  rm -f "$p" 2>/dev/null || true
done
notifyutil -p com.starmoor.facerotate.diag 2>/dev/null || true
sleep 0.4
FOUND=0
for p in /var/containers/Bundle/Application/.jbroot-*/tmp/facerotate_diag.json /var/jb/tmp/facerotate_diag.json /tmp/facerotate_diag.json; do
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
