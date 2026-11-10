#!/usr/bin/env bash
# e_step.sh — E 步：纯脚本解压（setsid 脱离会话），产出 /egova/onekey_install/oneinstall_v2/install.sh
# 用法：bash e_step.sh <公网IP>
set -uo pipefail
N1=${1:?用法: bash e_step.sh <公网IP>}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKDIR=/d/opencode/file/$(date +%F)
LOG=$WORKDIR/e-step.log
T0=$(date +%s)
mkdir -p "$WORKDIR"; exec > >(tee -a "$LOG") 2>&1
echo "==== E 步解压 $(date '+%F %T') node=$N1 ===="
elapsed() { echo "累计 $(( ($(date +%s)-T0)/60 )) 分钟"; }
R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }

# 1) 已在跑则不重复启动
STATE=$(R "$N1" --cmd "pgrep -f '[o]neinstall_v2\.sh' >/dev/null && echo R || echo D" 2>/dev/null | head -1)
if [ "$STATE" = "R" ]; then
  echo "[E] 检测到 oneinstall_v2.sh 已在远端运行，转入等待"
else
  echo "[E] setsid 脱离启动 oneinstall_v2.sh（解压全部 34 包）..."
  OUT=$(R "$N1" --cmd "cd /root && setsid nohup bash oneinstall_v2.sh < /dev/null > /root/init.log 2>&1 & sleep 3; pgrep -f '[o]neinstall_v2\.sh' >/dev/null && echo LAUNCHED || echo NOT_STARTED" 2>/dev/null | grep -E 'LAUNCHED|NOT_STARTED' | head -1)
  echo "  启动结果: ${OUT:-NO_ECHO}"
fi

# 2) 轮询直到 install.sh 出现（上限 60 分钟）
for i in $(seq 1 40); do
  sleep 90
  R2=$(R "$N1" --cmd "pgrep -f '[o]neinstall_v2\.sh' >/dev/null && echo R || echo D; ls -d /egova/onekey_install/oneinstall_v2/install.sh 2>/dev/null >/dev/null && echo HAS || echo NO; du -sb /egova 2>/dev/null | cut -f1" 2>/dev/null | head -3)
  ST=$(echo "$R2" | sed -n 1p); HAS=$(echo "$R2" | sed -n 2p); SZ=$(echo "$R2" | sed -n 3p)
  echo "$(date +%H:%M:%S) round=$i proc=$ST install_sh=$HAS egova_bytes=${SZ:-?} $(elapsed)"
  [ "$HAS" = "HAS" ] && { echo "[E] install.sh 已产出"; break; }
  if [ "$ST" = "D" ] && [ "$HAS" = "NO" ]; then
    echo "[E] 进程已退出但无 install.sh，查看 init.log："
    R "$N1" --cmd "tail -25 /root/init.log" 2>/dev/null
    exit 1
  fi
done

# 3) 验收
FINAL=$(R "$N1" --cmd "ls -l /egova/onekey_install/oneinstall_v2/install.sh 2>/dev/null; du -sh /egova 2>/dev/null; tail -5 /root/init.log" 2>/dev/null)
echo "$FINAL"
echo "==== E 步结束 $(elapsed) ===="
