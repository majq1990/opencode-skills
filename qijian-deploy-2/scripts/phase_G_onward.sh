#!/usr/bin/env bash
# phase_G_onward.sh —— 从 install.sh step0 跑到验收（异步发起 + 轮询）
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKDIR=${WORKDIR:-/d/opencode/file/2026-11-18}
LICENSE=${LICENSE:-172.21.133.146:11113}
T0=$(date +%s)

R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }
elapsed() { echo "累计 $(( ($(date +%s)-T0)/60 )) 分钟"; }
log() { echo "[$(date +%H:%M:%S)] $*"; }

N1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d' ' -f1); P1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d' ' -f2)
N2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d' ' -f1); P2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d' ' -f2)
N3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d' ' -f1); P3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d' ' -f2)
log "node1 $N1/$P1 node2 $N2/$P2 node3 $N3/$P3"

# 关闭 firewalld（pitfall 27）
log "关闭 firewalld"
for ip in $N1 $N2 $N3; do
  R "$ip" --cmd "systemctl stop firewalld 2>/dev/null; systemctl disable firewalld 2>/dev/null; systemctl is-active firewalld 2>/dev/null || true" >/dev/null 2>&1
done

# ---------- install step 执行器 ----------
launch_step() { # $1=step $2=输入文本 $3=超时秒
  local STEP=$1 INPUT=$2 TO=$3
  printf '%s\n' "$INPUT" > "$WORKDIR/step$STEP.txt"
  P "$N1" --cmd "cat > /root/s$STEP.txt" --input "$WORKDIR/step$STEP.txt" >/dev/null
  R "$N1" --cmd "cd /egova/onekey_install/oneinstall_v2 && setsid nohup timeout $TO bash install.sh < /root/s$STEP.txt > /root/s$STEP.log 2>&1 & sleep 6; pgrep -f '[i]nstall\.sh' >/dev/null && echo STEP_STARTED || echo STEP_NOT_STARTED" 2>/dev/null | grep -E 'STEP_' | head -1
}

step_busy() { R "$N1" --cmd "pgrep -f '[i]nstall\.sh' >/dev/null && echo BUSY || echo IDLE" 2>/dev/null | grep -E 'BUSY|IDLE' | head -1; }
wait_idle() { # $1=step $2=最长分钟
  local STEP=$1 MAXM=${2:-60} i
  for i in $(seq 1 "$MAXM"); do
    sleep 60
    [ "$(step_busy)" = "IDLE" ] && { log "step$STEP 进程结束（$(elapsed)）"; return 0; }
    [ $((i % 5)) -eq 0 ] && log "step$STEP 运行中（$(elapsed)）"
  done
  log "⚠️ step$STEP 等待超时"; return 1
}

YUM_PORT=7777
[ "$(R "$N1" --cmd "ss -tln 2>/dev/null | grep -c ':7777 '" 2>/dev/null | tr -dc '0-9' | head -c1)" != "0" ] && YUM_PORT=7778
log "yum 端口=$YUM_PORT"

log "=== step0 本地源 ==="
launch_step 0 "0
$YUM_PORT" 2400
wait_idle 0 50
R "$N1" --cmd "ls -d /egova/opt/repo/*/*/repodata >/dev/null 2>&1 && echo REPO_OK || echo REPO_FAIL; ls /etc/yum.repos.d/egova-oneinstall-local.repo >/dev/null 2>&1 && echo REPO_FILE_OK" 2>/dev/null | tail -2

log "=== step1 ansible ==="
launch_step 1 "1" 3000
wait_idle 1 50
R "$N1" --cmd "export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH; ansible --version 2>/dev/null | head -1" 2>/dev/null | tail -1

log "=== step2 加服务器 ==="
launch_step 2 "2
0" 1800
wait_idle 2 40
R "$N1" --cmd "for h in $P2 $P3; do timeout 8 ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 root@\$h hostname >/dev/null 2>&1 && echo OK_\$h || echo FAIL_\$h; done" 2>/dev/null | grep -E 'OK_|FAIL_' | tail -2

# ---------- G2 支持软件预装 ----------
log "=== G2 支持软件预装 ==="
SUPPORT_CMD='export PATH=/egova/onekey_install/oneinstall_v2/src/bin:$PATH; cd /egova/onekey_install/oneinstall_v2/shell/tools'
for sw in "mysql:node1" "redis:node1" "redis:node3" "nacos:node1" "TDengine:node1" "TDengine3:node2" "zookeeper:node3" "kafka:node3" "postgresql:node1"; do
  T=${sw%%:*}; H=${sw##*:}
  log "  >>> $T @ $H"
  R "$N1" --cmd "$SUPPORT_CMD; echo y | timeout 3000 bash i_software.sh $T $H > /root/sw_${T}_${H}.log 2>&1; echo RC=\$?" 2>/dev/null | tail -1
  n=$(R "$N1" --cmd "grep -cE 'failed=1|安装失败' /root/sw_${T}_${H}.log 2>/dev/null | head -1" 2>/dev/null | tr -dc '0-9' | head -c3)
  [ "${n:-1}" = "0" ] && log "    ✅ $T@$H" || log "    ⚠️ $T@$H 有失败"
done
elapsed

# ---------- G3 依赖预填 ----------
log "=== G3 依赖预填 ==="
P "$N1" --cmd "cat > /root/fill_depends.txt" --input "$SCRIPT_DIR/fill_depends.txt" >/dev/null
R "$N1" --cmd "bash /root/fill_depends.txt" 2>/dev/null | grep -E 'FILLED=|STILL_MISS' | tail -3

# ---------- step3 部署 ----------
log "=== step3 部署 ==="
STEP3_INPUT=$(printf '3\n1\n1\n1\nq\n3\n2\n1\n'; for i in $(seq 1 40); do printf 'y\n'; done)
launch_step 3 "$STEP3_INPUT" 1800
sleep 60
wait_idle 3 20 || true

# ---------- H 监控部署 ----------
log "=== H 监控部署 ==="
for i in $(seq 1 90); do
  sleep 120
  FLAG=$(R "$N1" --cmd "cat /egova/log/oneinstall/deploy.flag 2>/dev/null || echo RUNNING" 2>/dev/null | tr -d '\r' | head -1)
  log "flag=$FLAG elapsed=$(elapsed)"
  case "$FLAG" in *done*) break;; esac
done
elapsed

# ---------- H2 服务补齐 ----------
log "=== H2 服务补齐 ==="
python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/svc_ensure.sh" /root/svc_ensure.sh >/dev/null 2>&1
R "$N1" --cmd "sed -i 's/\r$//' /root/svc_ensure.sh; bash /root/svc_ensure.sh $P2 $P3" 2>/dev/null | tail -25
elapsed

# ---------- I 验收 ----------
log "=== I 验收 ==="
sleep 60
ENTRY=$(R "$N1" --cmd "curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8080/eurbanpro/index.html" 2>/dev/null | tr -dc '0-9' | head -c3)
log "入口 http://$N1:8080/eurbanpro/index.html → HTTP $ENTRY"
python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/acc_verify.sh" /root/acc_verify.sh >/dev/null 2>&1
R "$N1" --cmd "sed -i 's/\r$//' /root/acc_verify.sh; bash /root/acc_verify.sh 2>/dev/null | grep -aE 'FAIL|结果:' | tail -20" 2>/dev/null
log "=== 阶段完成 入口=$ENTRY 耗时 $(( ($(date +%s)-T0)/60 )) 分钟 ==="
