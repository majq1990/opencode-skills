#!/usr/bin/env bash
# rerun_round1.sh —— os-release 修复后重跑部署 + 正确监控 + 服务补齐 + 验收
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
N1=${N1:-8.160.169.143}; P2=${P2:-172.21.133.149}; P3=${P3:-172.21.133.148}
T0=$(date +%s)
R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
log() { echo "[$(date +%H:%M:%S)] $*"; }

log "=== 清掉旧 flag，重启非交互部署 ==="
R "$N1" --cmd "rm -f /egova/log/oneinstall/deploy.flag; cd /egova/onekey_install/oneinstall_v2 && setsid nohup env YES_COUNT=200 bash deploy_noninteractive.sh 2 1 > /root/deploy_ni2.log 2>&1 & sleep 25; pgrep -af '[r]un_deploy_bg' | head -2" 2>/dev/null | head -4

log "=== 监控部署 ==="
FINAL="TIMEOUT"
for i in $(seq 1 90); do
  sleep 120
  ST=$(R "$N1" --cmd "if [ -f /egova/log/oneinstall/deploy.flag ]; then cat /egova/log/oneinstall/deploy.flag; else echo NOFLAG; fi" 2>/dev/null | tr -d '\r' | head -1)
  PROCS=$(R "$N1" --cmd "pgrep -c -f '[r]un_deploy_bg' 2>/dev/null || echo 0" 2>/dev/null | tr -dc '0-9' | head -c3)
  log "flag=$ST run_deploy_bg=${PROCS:-0} 累计 $(( ($(date +%s)-T0)/60 )) 分钟"
  case "$ST" in
    done*) FINAL=done; break;;
    failed*) FINAL=failed; break;;
  esac
  if [ "$ST" = "NOFLAG" ] && [ "${PROCS:-0}" = "0" ] && [ "$i" -ge 3 ]; then
    log "⚠️ 既无 flag 也无部署进程，判定为未启动成功"; FINAL=NOSTART; break
  fi
done
log "部署结果: $FINAL"

if [ "$FINAL" != "done" ]; then
  log "=== 失败诊断 ==="
  R "$N1" --cmd "L=\$(ls -t /egova/log/oneinstall/deploy_2026*.log 2>/dev/null | grep -v summary | head -1); echo log=\$L; grep -A6 'PLAY RECAP' \$L 2>/dev/null | tail -6; grep -aE 'fatal:|FAILED!' \$L 2>/dev/null | tail -5 | cut -c1-200" 2>/dev/null
  log "=== 不释放机器，等人工决定 ==="
  exit 1
fi

log "=== 服务补齐 ==="
python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/svc_ensure.sh" /root/svc_ensure.sh >/dev/null 2>&1
R "$N1" --cmd "sed -i 's/\r$//' /root/svc_ensure.sh; bash /root/svc_ensure.sh $P2 $P3" 2>/dev/null | tail -25

log "=== 验收 ==="
sleep 60
ENTRY=$(R "$N1" --cmd "curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8080/eurbanpro/index.html" 2>/dev/null | tr -dc '0-9' | head -c3)
log "入口 http://$N1:8080/eurbanpro/index.html → HTTP $ENTRY"
python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/acc_verify.sh" /root/acc_verify.sh >/dev/null 2>&1
R "$N1" --cmd "sed -i 's/\r$//' /root/acc_verify.sh; bash /root/acc_verify.sh 2>/dev/null | grep -aE 'FAIL|结果:' | tail -20" 2>/dev/null
log "=== 完成 入口=$ENTRY 累计 $(( ($(date +%s)-T0)/60 )) 分钟 ==="
