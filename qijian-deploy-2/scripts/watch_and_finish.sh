#!/usr/bin/env bash
# watch_and_finish.sh —— 等第1轮部署跑完，然后自动服务补齐 + 验收
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKDIR=${WORKDIR:-/d/opencode/file/2026-11-18}
T0=$(date +%s)
R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
log() { echo "[$(date +%H:%M:%S)] $*"; }

N1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d' ' -f1); P1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d' ' -f2)
N2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d' ' -f1); P2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d' ' -f2)
N3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d' ' -f1); P3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d' ' -f2)
log "node1=$N1 node2=$N2 node3=$N3"

# 上传（带重试，2026-11-19 实测 sftp 偶发失败）
put_retry() { local src=$1 dst=$2 i; for i in 1 2 3; do python "$SCRIPT_DIR/rrun.py" put "$N1" "$src" "$dst" >/dev/null 2>&1 && return 0; sleep 5; done; return 1; }
put_retry "$SCRIPT_DIR/svc_ensure.sh" /root/svc_ensure.sh && log "svc_ensure.sh 已上传" || log "⚠️ svc_ensure.sh 上传失败"
put_retry "$SCRIPT_DIR/acc_verify.sh" /root/acc_verify.sh && log "acc_verify.sh 已上传" || log "⚠️ acc_verify.sh 上传失败"

log "等待部署完成（最多 150 分钟）..."
DONE=0
for i in $(seq 1 75); do
  sleep 120
  ST=$(R "$N1" --cmd "if [ -f /egova/log/oneinstall/deploy.flag ]; then cat /egova/log/oneinstall/deploy.flag; else echo NOFLAG; fi; pgrep -c -f '[r]un_deploy_bg' 2>/dev/null || echo 0" 2>/dev/null | tr '\n' ' ')
  log "state: $ST  累计 $(( ($(date +%s)-T0)/60 )) 分钟"
  case "$ST" in
    *"done "*) DONE=1; break;;
    *NOFLAG*"0"*) : ;;   # 还在准备
  esac
done
[ "$DONE" = 1 ] && log "部署结束: done" || log "⚠️ 等待超时，按当前状态继续"

log "=== 服务补齐 ==="
R "$N1" --cmd "sed -i 's/\r$//' /root/svc_ensure.sh 2>/dev/null; bash /root/svc_ensure.sh $P2 $P3" 2>/dev/null | tail -25
log "累计 $(( ($(date +%s)-T0)/60 )) 分钟"

log "=== 验收 ==="
sleep 30
ENTRY=$(R "$N1" --cmd "curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8080/eurbanpro/index.html" 2>/dev/null | tr -dc '0-9' | head -c3)
log "入口 http://$N1:8080/eurbanpro/index.html → HTTP $ENTRY"
R "$N1" --cmd "sed -i 's/\r$//' /root/acc_verify.sh 2>/dev/null; bash /root/acc_verify.sh 2>/dev/null | grep -aE 'FAIL|结果:' | tail -20" 2>/dev/null
log "=== 收尾完成 入口=$ENTRY ==="
