#!/usr/bin/env bash
# run_step.sh — 执行 install.sh 某一步（setsid 脱离 + 超时），本地不等待
# 用法：bash run_step.sh <IP> <步号> <输入文件> <超时秒>
set -uo pipefail
IP=${1:?}; STEP=${2:?}; IN=${3:?}; TO=${4:-1500}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }
P "$IP" --cmd "cat > /root/s${STEP}.txt" --input "$IN" >/dev/null
# 本地异步发出，不等回包（远端 setsid 已脱离，本地断开不影响）
( python "$SCRIPT_DIR/rrun.py" exec "$IP" --cmd "cd /egova/onekey_install/oneinstall_v2 && setsid nohup timeout $TO bash install.sh < /root/s${STEP}.txt > /root/s${STEP}.log 2>&1 & sleep 6; echo STARTED" >/dev/null 2>&1 & ) 
sleep 20
echo "  step$STEP 已发出（20 秒后请用远端状态确认）"
