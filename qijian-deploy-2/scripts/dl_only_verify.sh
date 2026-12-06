#!/usr/bin/env bash
# dl_only_verify.sh — 只验证下载（不解压），专门回归 setsid 会话脱离修复
# 判定：单次连续下载能突破 2GB 不僵死 = 修复生效（旧版必卡在 ~1.386GB）
set -uo pipefail
N1=${1:?用法: bash dl_only_verify.sh <公网IP>}; PROJECT=${2:-faq}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKDIR=/d/opencode/file/$(date +%F)
LOG=$WORKDIR/dl-only.log
T0=$(date +%s)
# D15：包下载账号口令不再写死；优先 DL_PASS，其次 ROOT_PASS / 密钥文件
DL_USER=${DL_USER:-majianquan}
DL_PASS=${DL_PASS:-${ROOT_PASS:-}}
if [ -z "${DL_PASS:-}" ] && [ -f "${DL_PASS_FILE:-$HOME/.qijian/dl_pass}" ]; then
  DL_PASS=$(head -1 "${DL_PASS_FILE:-$HOME/.qijian/dl_pass}")
fi
[ -n "${DL_PASS:-}" ] || { echo "[FATAL] 未配置 DL_PASS/ROOT_PASS（或 ~/.qijian/dl_pass），拒绝生成明文输入"; exit 2; }
mkdir -p "$WORKDIR"; exec > >(tee -a "$LOG") 2>&1
echo "==== 下载专项验证 $(date '+%F %T') node=$N1 ===="
elapsed() { echo "累计 $(( ($(date +%s)-T0)/60 )) 分钟"; }
R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }

# SSH 基础
PUB=$(cat ~/.ssh/id_rsa.pub)
R "$N1" --cmd "mkdir -p ~/.ssh && chmod 700 ~/.ssh; grep -qF '${PUB:20:40}' ~/.ssh/authorized_keys 2>/dev/null || echo '$PUB' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; echo SSH_OK" | grep -q SSH_OK || { echo "SSH_FAIL"; exit 1; }
echo "[C] SSH OK"

# 下载脚本与输入
R "$N1" --cmd "cd /root && curl -sL -m 60 -o dl_v2.sh http://oneops.egova.com.cn:8093/one/v2/dl_v2.sh && chmod +x dl_v2.sh && echo DL_OK" | grep -q DL_OK || { echo "DL_SH_FAIL"; exit 2; }
printf 'timeout = 30\ndns_timeout = 30\nread_timeout = 30\nconnect_timeout = 20\ntries = 10\nretry_connrefused = on\nwaitretry = 5\n' > "$WORKDIR/wgetrc"
P "$N1" --cmd "cat > /root/.wgetrc" --input "$WORKDIR/wgetrc" >/dev/null
printf '3\n1\n1\n2\n2\n\n%s\n%s\n%s\n0\n' "$DL_USER" "$DL_PASS" "$PROJECT" > "$WORKDIR/dl_input.txt"
P "$N1" --cmd "cat > /root/dl_input.txt" --input "$WORKDIR/dl_input.txt" >/dev/null
rm -f "$WORKDIR/dl_input.txt" 2>/dev/null || true   # D15：上传后删除本地明文输入

# setsid 脱离启动（v1.4.0 修复点）
echo "[D] setsid 脱离启动..."
OUT=$(R "$N1" --cmd "cd /root && setsid nohup bash dl_v2.sh < /root/dl_input.txt > /root/dl_run.log 2>&1 & sleep 3; pgrep -f '[d]l_v2\.sh' >/dev/null && echo LAUNCHED || echo NOT_STARTED" 2>/dev/null | grep -E 'LAUNCHED|NOT_STARTED' | head -1)
echo "  启动结果: ${OUT:-NO_ECHO}"
[ "$OUT" = "LAUNCHED" ] || { echo "LAUNCH_FAIL"; exit 3; }

# 观察：每 3 分钟记录总字节，重点看能否突破 2GB
MAXBYTES=0; STALL=0; LAST=0; ROUND=0
for i in $(seq 1 60); do
  sleep 180; ROUND=$((ROUND+1))
  R2=$(R "$N1" --cmd "pgrep -f '[d]l_v2\.sh' >/dev/null && echo R || echo D; ls /root/*.tar.gz 2>/dev/null | wc -l; du -cb /root/*.tar.gz 2>/dev/null | tail -1 | cut -f1" 2>/dev/null | head -3)
  ST=$(echo "$R2" | sed -n 1p); N=$(echo "$R2" | sed -n 2p); B=$(echo "$R2" | sed -n 3p)
  [ -n "${B:-}" ] && [ "$B" -gt "$MAXBYTES" ] 2>/dev/null && MAXBYTES=$B
  echo "$(date +%H:%M:%S) r=$ROUND dl=$ST pkgs=$N bytes=${B:-?} max=$MAXBYTES $(elapsed)"
  if [ "$ST" = "R" ] && [ "${B:-0}" = "$LAST" ]; then STALL=$((STALL+1)); elif [ "$ST" = "R" ]; then STALL=0; fi
  LAST=${B:-$LAST}
  if [ "$STALL" -ge 3 ]; then
    echo ">>> 僵死（连续 9 分钟零增长），MAXBYTES=$MAXBYTES"
    R "$N1" --cmd "pkill -f '[d]l_v2\.sh'; pkill -f '[w]get.*oneops'; sleep 2; echo K" >/dev/null 2>&1
    STALL=0
    # 立即重启再观察（验证重启后能否继续突破）
    OUT=$(R "$N1" --cmd "cd /root && setsid nohup bash dl_v2.sh < /root/dl_input.txt >> /root/dl_run.log 2>&1 & sleep 3; pgrep -f '[d]l_v2\.sh' >/dev/null && echo LAUNCHED || echo NOT_STARTED" 2>/dev/null | grep -E 'LAUNCHED|NOT_STARTED' | head -1)
    echo "  重启: ${OUT:-NO_ECHO}"
  fi
  # 判定：包数 >= 30 且进程已退出 = 全量下完
  if [ "${N:-0}" -ge 30 ] && [ "$ST" = "D" ]; then echo ">>> 下载完成 pkgs=$N max=$MAXBYTES $(elapsed)"; break; fi
done
echo "==== 结果：峰值字节 $MAXBYTES（>2GB = setsid 修复生效；≈1.386GB = 仍僵死）$(elapsed) ===="
