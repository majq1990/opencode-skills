#!/usr/bin/env bash
# dl_verify.sh — 单机验证：下载→解压→install 菜单（v5.1 逻辑原样复用，供新机回归验证）
# 用法：bash dl_verify.sh <node1公网IP> [--project faq]
# 成功判据：install.sh 喂 q 能吐出操作台菜单（含"请选择"与"退出安装"）
set -uo pipefail

N1=${1:?用法: bash dl_verify.sh <公网IP>}; PROJECT=${2:-faq}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKDIR=/d/opencode/file/$(date +%F)
LOG=$WORKDIR/dl-verify.log
LICENSE='172.21.133.146:11113'
T0=$(date +%s)
# D15：包下载账号口令不再写死；优先 DL_PASS，其次 ROOT_PASS / 密钥文件
DL_USER=${DL_USER:-majianquan}
DL_PASS=${DL_PASS:-${ROOT_PASS:-}}
if [ -z "${DL_PASS:-}" ] && [ -f "${DL_PASS_FILE:-$HOME/.qijian/dl_pass}" ]; then
  DL_PASS=$(head -1 "${DL_PASS_FILE:-$HOME/.qijian/dl_pass}")
fi
[ -n "${DL_PASS:-}" ] || { echo "[FATAL] 未配置 DL_PASS/ROOT_PASS（或 ~/.qijian/dl_pass），拒绝生成明文输入"; exit 2; }

mkdir -p "$WORKDIR"; exec > >(tee -a "$LOG") 2>&1
echo "==== 单机验证 $(date '+%F %T') node1=$N1 项目=$PROJECT ===="

elapsed() { echo "累计 $(( ($(date +%s)-T0)/60 )) 分钟"; }
R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }
die() { echo "【VERIFY FAIL · $1】$2（$(elapsed)）"; exit 1; }
dl_alive() { R "$N1" --cmd "pgrep -f '[d]l_v2\.sh' >/dev/null && echo R || echo D" 2>/dev/null | head -1; }
launch_dl() { # 完全脱离 SSH 会话启动（血规则 2026-11-10：不加 setsid 会被通道回收 SIGHUP 打断）
  # setsid = 新会话无控制终端；stdin 来自输入文件（天然非 TTY）；末尾禁止再加 < /dev/null（会覆盖输入文件）
  # 命令 3 秒内返回，本地通道随即关闭，下载进程不受影响
  OUT=$(R "$N1" --cmd "cd /root && setsid nohup flock -n /root/dl_v2.lock bash dl_v2.sh < /root/dl_input.txt > /root/dl_run.log 2>&1 & sleep 3; pgrep -f '[d]l_v2\.sh' >/dev/null && echo LAUNCHED || echo NOT_STARTED" 2>/dev/null | grep -E 'LAUNCHED|NOT_STARTED' | head -1)
  echo "  dl_v2 启动结果: ${OUT:-NO_ECHO}"
  [ "$OUT" = "LAUNCHED" ] && echo "  dl_v2 存活确认（已脱离会话）" || echo "  ⚠️ dl_v2 未见存活，下一轮重试"
}
wait_dl() {
  for i in $(seq 1 24); do
    sleep 300
    R=$(R "$N1" --cmd "pgrep -f '[d]l_v2\.sh' >/dev/null && echo R || echo D; ls /root/*.tar.gz 2>/dev/null | wc -l; du -cb /root/*.tar.gz 2>/dev/null | tail -1 | cut -f1" 2>/dev/null | head -3)
    ST=$(echo "$R" | sed -n 1p); N=$(echo "$R" | sed -n 2p); BYTES=$(echo "$R" | sed -n 3p)
    echo "$(date +%H:%M:%S) dl=$ST pkgs=$N bytes=${BYTES:-?} elapsed=$(elapsed)"
    if [ "$ST" = "R" ] && [ -n "${BYTES:-}" ] && [ "$BYTES" = "$LAST_BYTES" ] && [ "$BYTES" != "0" ]; then
      STALL=$((STALL+1))
    else
      STALL=0
    fi
    LAST_BYTES=${BYTES:-$LAST_BYTES}
    if [ "$STALL" -ge 3 ]; then
      echo "$(date +%H:%M:%S) 僵死确认（15 分钟零增长），杀树重跑"
      R "$N1" --cmd "pkill -f '[d]l_v2\.sh'; pkill -f '[w]get.*oneops'; sleep 2; echo KILLED" >/dev/null 2>&1
      STALL=0; ST=D
    fi
    if [ -z "${ST:-}" ] && [ -z "${N:-}" ]; then
      EMPTY=$((EMPTY+1))
    else
      EMPTY=0
    fi
    [ "$EMPTY" -ge 6 ] && die SSH失败 "node1 连续 30 分钟无响应"
    [ "$ST" = "D" ] && break
  done
}

# ---------- C SSH（公钥分发 + 本机自 trust，单机版） ----------
echo "[C] SSH 初始化..."
PUB=$(cat ~/.ssh/id_rsa.pub)
R "$N1" --cmd "mkdir -p ~/.ssh && chmod 700 ~/.ssh; grep -qF '${PUB:20:40}' ~/.ssh/authorized_keys 2>/dev/null || echo '$PUB' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; [ -f ~/.ssh/id_rsa.pub ] || ssh-keygen -t rsa -N '' -f ~/.ssh/id_rsa >/dev/null 2>&1; cat ~/.ssh/id_rsa.pub >> ~/.ssh/authorized_keys; sort -u ~/.ssh/authorized_keys -o ~/.ssh/authorized_keys; ssh-keyscan -T 5 127.0.0.1 2>/dev/null >> ~/.ssh/known_hosts; echo SSH_OK" \
  | grep -q SSH_OK || die SSH失败 "公钥分发 $N1"

# ---------- D 下载 ----------
echo "[D] 获取 dl_v2.sh 并启动官方下载..."
R "$N1" --cmd "cd /root && curl -sL -m 60 -o dl_v2.sh http://oneops.egova.com.cn:8093/one/v2/dl_v2.sh && chmod +x dl_v2.sh && ls -l dl_v2.sh" | grep -q dl_v2.sh \
  || die 资源下载失败 "dl_v2.sh 下载失败"
printf 'timeout = 30\ndns_timeout = 30\nread_timeout = 30\nconnect_timeout = 20\ntries = 10\nretry_connrefused = on\nwaitretry = 5\n' > "$WORKDIR/wgetrc"
P "$N1" --cmd "cat > /root/.wgetrc" --input "$WORKDIR/wgetrc" >/dev/null
printf '3\n1\n1\n2\n2\n\n%s\n%s\n%s\n0\n' "$DL_USER" "$DL_PASS" "$PROJECT" > "$WORKDIR/dl_input.txt"
P "$N1" --cmd "cat > /root/dl_input.txt" --input "$WORKDIR/dl_input.txt" >/dev/null
rm -f "$WORKDIR/dl_input.txt" 2>/dev/null || true   # D15：上传后删除本地明文输入
if [ "$(dl_alive)" = "R" ]; then
  echo "[D] 检测到 dl_v2 已在远端运行，转入等待"
else
  launch_dl
fi
DL_OK=0; STALL=0; LAST_BYTES=0; EMPTY=0
for round in $(seq 1 12); do
  wait_dl
  N=$(R "$N1" --cmd "ls /root/*.tar.gz 2>/dev/null | wc -l" 2>/dev/null | head -1)
  if [ "${N:-0}" -ge 30 ] && [ "$ST" = "D" ]; then DL_OK=1; break; fi
  if [ "$ST" = "R" ]; then echo "$(date +%H:%M:%S) 仍在下载中，继续等"; continue; fi
  [ "$ST" = "D" ] && { echo "$(date +%H:%M:%S) round=$round 下载未完成（pkgs=$N），真重跑 dl_v2"; launch_dl; }
done
[ "$DL_OK" = 1 ] || die 资源下载失败 "多轮重试后仍未完成"
echo "下载完成（$N 包）"; elapsed

# ---------- E 初始化（E 驱动重试） ----------
echo "[E] oneinstall_v2.sh 初始化..."
E_ROUND=0
while true; do
  R "$N1" --cmd "cd /root && timeout 1800 bash oneinstall_v2.sh < /dev/null > /root/init.log 2>&1; echo INIT_DONE; ls -d /egova/onekey_install/oneinstall_v2/install.sh && echo INIT_OK" \
    | grep -q INIT_OK && break
  FAIL_PKG=$(R "$N1" --cmd "grep '失败' /root/init.log 2>/dev/null | grep -o 'oneinstall_v2[^ ]*\.tar\.gz' | head -1" 2>/dev/null | grep tar.gz | head -1 || true)
  echo "[E] 初始化失败，坏包定位：${FAIL_PKG:-未知}"
  [ -z "${FAIL_PKG:-}" ] && die 初始化失败 "未产出 install.sh 且定位不到坏包（查看 /root/init.log）"
  [ "$E_ROUND" -ge 2 ] && die 初始化失败 "坏包反复出现:$FAIL_PKG"
  R "$N1" --cmd "cd /root && rm -f $FAIL_PKG && echo REMOVED" >/dev/null 2>&1
  E_ROUND=$((E_ROUND+1))
  launch_dl
  ST=X; while [ "$ST" != "D" ]; do wait_dl; done
done
echo "[E] 初始化完成"; elapsed

# ---------- V 菜单验收 ----------
echo "[V] install.sh 菜单验收（喂 q 退出）..."
R "$N1" --cmd "cd /egova/onekey_install/oneinstall_v2 && echo q | timeout 60 bash install.sh 2>&1 | head -25" 2>/dev/null > "$WORKDIR/menu.txt"; cat "$WORKDIR/menu.txt"
grep -q "请选择" "$WORKDIR/menu.txt" && grep -q "退出" "$WORKDIR/menu.txt" \
  && { echo "==== VERIFY PASS：install 操作台正常（$(elapsed)） ===="; } \
  || die 菜单验收失败 "install.sh 未吐出操作台菜单"
