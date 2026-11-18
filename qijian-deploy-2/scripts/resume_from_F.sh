#!/usr/bin/env bash
# resume_from_F.sh —— 从「F 配置渲染」接管已采购+已解压的环境，跑到验收
# 背景：2026-11-19 第一轮在 E 步因本地 paramiko 读超时误判为失败，服务端其实已解压完成。
# 设计：install.sh 各步骤改为「setsid 异步发起 + 远端轮询」，本地不再长连接阻塞。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKDIR=${WORKDIR:-/d/opencode/file/2026-11-19}
LICENSE=${LICENSE:-172.21.133.146:11113}
PROJECT=${PROJECT:-faq}
T0=$(date +%s)

R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }
elapsed() { echo "累计 $(( ($(date +%s)-T0)/60 )) 分钟"; }

[ -s "$WORKDIR/instances.txt" ] || { echo "缺 $WORKDIR/instances.txt"; exit 2; }
N1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d' ' -f1); P1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d' ' -f2)
N2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d' ' -f1); P2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d' ' -f2)
N3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d' ' -f1); P3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d' ' -f2)
echo "node1 $N1/$P1  node2 $N2/$P2  node3 $N3/$P3"

# ---------- F 渲染（容错版，不用 set -e） ----------
echo "[F] 配置渲染..."
R "$N1" --cmd "export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH; which yq >/dev/null 2>&1 || (curl -sL -m 120 -o /usr/local/bin/yq https://github.com/mikefarah/yq/releases/download/v4.44.3/yq_linux_amd64 && chmod 755 /usr/local/bin/yq); yq --version | head -1" | tail -1

printf 'P1=%s\nP2=%s\nP3=%s\nLICENSE=%s\n' "$P1" "$P2" "$P3" "$LICENSE" > "$WORKDIR/render.env"
cat > "$WORKDIR/render.friday.txt" << REND
#!/usr/bin/env bash
export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH
OI=/egova/onekey_install/oneinstall_v2
INV=\$OI/ansible/inventory
ALL=\$OI/ansible/group_vars/all.yml
. /egova/render.env
ERRS=0
try() { "\$@" 2>/dev/null || ERRS=\$((ERRS+1)); }
try yq -i '.all.hosts.node1.ansible_ssh_host = "'"$P1"'"' \$INV/hosts.yml
try yq -i '.all.hosts.node2.ansible_ssh_host = "'"$P2"'"' \$INV/hosts.yml
try yq -i '.all.hosts.node3.ansible_ssh_host = "'"$P3"'"' \$INV/hosts.yml
try yq -i '.all.hosts.node1.ansible_ssh_port = "22"' \$INV/hosts.yml
try yq -i '.all.hosts.node2.ansible_ssh_port = "22"' \$INV/hosts.yml
try yq -i '.all.hosts.node3.ansible_ssh_port = "22"' \$INV/hosts.yml
for pair in \\
  "ip_db_biz:node1" "ip_db_stat:node1" "ip_web_redis:node1" "ip_web_nacos:node1" \\
  "ip_tool_postgis:node1" "ip_db_tdengine:node1" "ip_web_media:node1" "ip_web_job:node1" \\
  "ip_web_gis:node2" "ip_web_linglong:node2" "ip_web_xuanzang:node2" "ip_web_evaluation:node2" \\
  "ip_web_materials:node2" "ip_web_gisserver:node2" "ip_db_tdengine_3:node2" \\
  "ip_web_eurbanpro_sms:node2" "ip_web_eurbanpro_patrol_gather:node2" "ip_web_eurbanpro_trajectory:node2" \\
  "ip_web_eurbanpro:node3" "ip_web_usercenter:node3" "ip_web_dataflow:node3" "ip_web_dataflow_zookeeper:node3" \\
  "ip_web_dex:node3" "ip_web_other:node3" "ip_web_kafka:node3" "ip_web_usercenter_redis:node3" \\
  "ip_web_eurbanpro_media:node3" "ip_web_export:node3" "ip_web_uma:node3" ; do
  key=\${pair%%:*}; host=\${pair#*:}
  try yq -i '.'"\$key"'.hosts.master = "'"\$host"'"' \$INV/eurbanpro_multi_server.yml
done
try yq -i '.ip_web_eurbanpro.hosts.slave = ["node2"]' \$INV/eurbanpro_multi_server.yml
try yq -i '.ip_web_usercenter.hosts.slave = ["node2"]' \$INV/eurbanpro_multi_server.yml
try yq -i '.ip_web_dex.hosts.slave = ["node2"]' \$INV/eurbanpro_multi_server.yml
try yq -i '.egova_license_url = "'"\$LICENSE"'"' \$ALL
try yq -i '.service |= with_entries(.value = (.value // {}))' \$INV/metadata.yml
echo "RENDER_ERRS=\$ERRS"
REND
P "$N1" --cmd "cat > /root/render.env" --input "$WORKDIR/render.env" >/dev/null
P "$N1" --cmd "cat > /root/render.friday.txt" --input "$WORKDIR/render.friday.txt" >/dev/null
R "$N1" --cmd "sed -i 's/\r$//' /root/render.friday.txt; bash /root/render.friday.txt" 2>&1 | grep -E 'RENDER_ERRS|RENDER_OK' | tail -2

CHK=$(R "$N1" --cmd "export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH; yq '.all.hosts | [.node1.ansible_ssh_host,.node2.ansible_ssh_host,.node3.ansible_ssh_host] | join(\",\")' /egova/onekey_install/oneinstall_v2/ansible/inventory/hosts.yml" 2>/dev/null | tail -1 | tr -d '\r')
echo "hosts.yml = $CHK"
[ "$CHK" = "$P1,$P2,$P3" ] || { echo "❌ hosts.yml IP 不对，停止"; exit 3; }
echo "渲染完成"; elapsed

# ---------- G install.sh 0/1/2/3（异步发起 + 轮询） ----------
run_step_async() { # $1=步号 $2=输入文本 $3=超时秒 $4=完成判据命令（在 node1 执行，输出 DONE 视为完成）
  local STEP=$1 INPUT=$2 TO=$3 MARK=$4
  echo "[G] step$STEP 发起..."
  printf '%s\n' "$INPUT" > "$WORKDIR/step$STEP.txt"
  P "$N1" --cmd "cat > /root/s$STEP.txt" --input "$WORKDIR/step$STEP.txt" >/dev/null
  R "$N1" --cmd "cd /egova/onekey_install/oneinstall_v2 && setsid nohup timeout $TO bash install.sh < /root/s$STEP.txt > /root/s$STEP.log 2>&1 & sleep 5; pgrep -f '[i]nstall\.sh' >/dev/null && echo STARTED || echo NOT_STARTED" | grep -E 'STARTED|NOT_STARTED' | head -1
  local i
  for i in $(seq 1 120); do
    sleep 30
    local ST
    ST=$(R "$N1" --cmd "pgrep -f '[i]nstall\.sh' >/dev/null && echo RUNNING || echo IDLE; eval \"$MARK\" 2>/dev/null && echo DONE || echo PENDING" 2>/dev/null | tr '\n' ' ')
    case "$ST" in
      *DONE*) echo "   step$STEP 完成（$(elapsed)）"; return 0;;
      *RUNNING*) [ $((i % 4)) -eq 0 ] && echo "   step$STEP 运行中（$(elapsed)）";;
      *IDLE*) echo "   step$STEP 进程已退出且判据未满足（$(elapsed)），继续观察一轮";;
    esac
  done
  echo "   ⚠️ step$STEP 超时未达判据"; return 1
}

YUM_PORT=7777
R "$N1" --cmd "ss -tln 2>/dev/null | grep -q ':7777 ' && echo USED || echo FREE" 2>/dev/null | grep -q USED && YUM_PORT=7778
echo "yum 端口=$YUM_PORT"

run_step_async 0 "0
$YUM_PORT" 2400 "ls /egova/opt/repo/*/*/repodata >/dev/null 2>&1 && echo DONE"
run_step_async 1 "1" 3000 "export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH; ansible --version >/dev/null 2>&1 && echo DONE"
run_step_async 2 "2
0" 1800 "ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 root@$P2 hostname >/dev/null 2>&1 && ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 root@$P3 hostname >/dev/null 2>&1 && echo DONE"

# ---------- G2 支持软件预装 ----------
echo "[G2] 支持软件预装..."
SUPPORT_CMD='export PATH=/egova/onekey_install/oneinstall_v2/src/bin:$PATH; cd /egova/onekey_install/oneinstall_v2/shell/tools'
for sw in "mysql:node1" "redis:node1" "redis:node3" "nacos:node1" "TDengine:node1" "TDengine3:node2" "zookeeper:node3" "kafka:node3" "postgresql:node1"; do
  T=${sw%%:*}; H=${sw##*:}
  echo "  >>> $T @ $H"
  R "$N1" --cmd "$SUPPORT_CMD; echo y | timeout 3000 bash i_software.sh $T $H > /root/sw_${T}_${H}.log 2>&1; echo RC=\$?" 2>/dev/null | tail -1
  R "$N1" --cmd "grep -cE 'failed=1|安装失败' /root/sw_${T}_${H}.log 2>/dev/null | head -1" 2>/dev/null | grep -q '^0$' \
    && echo "    ✅ $T@$H" || echo "    ⚠️ $T@$H 有失败（/root/sw_${T}_${H}.log）"
done
elapsed

# ---------- G3 依赖预填 ----------
echo "[G3] 依赖预填..."
P "$N1" --cmd "cat > /root/fill_depends.txt" --input "$SCRIPT_DIR/fill_depends.txt" >/dev/null
R "$N1" --cmd "bash /root/fill_depends.txt" 2>/dev/null | grep -E 'FILLED=|STILL_MISS' | tail -3

# ---------- step3 部署 ----------
STEP3_INPUT=$(printf '3\n1\n1\n1\nq\n3\n2\n1\n'; for i in $(seq 1 40); do printf 'y\n'; done)
run_step_async 3 "$STEP3_INPUT" 1200 "ls /egova/log/oneinstall/deploy.flag >/dev/null 2>&1 && echo DONE"

# ---------- H 监控部署 ----------
echo "[H] 监控部署（只读日志）..."
for i in $(seq 1 80); do
  sleep 120
  R=$(R "$N1" --cmd "L=\$(ls -t /egova/log/oneinstall/deploy_2026*.log 2>/dev/null | grep -v summary | head -1); date +%H:%M; cat /egova/log/oneinstall/deploy.flag 2>/dev/null || echo RUNNING; grep -c '部署主体结束' \$L 2>/dev/null" 2>/dev/null | tr '\n' ' ')
  echo "$(date +%H:%M:%S) $R elapsed=$(elapsed)"
  echo "$R" | grep -q 'done' && break
done
elapsed

# ---------- H2 服务补齐 ----------
echo "[H2] 服务补齐..."
python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/svc_ensure.sh" /root/svc_ensure.sh >/dev/null 2>&1
R "$N1" --cmd "sed -i 's/\r$//' /root/svc_ensure.sh; bash /root/svc_ensure.sh $P2 $P3" 2>/dev/null | tail -25
elapsed

# ---------- I 验收 ----------
echo "[I] 验收..."
sleep 60
ENTRY=$(R "$N1" --cmd "curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8080/eurbanpro/index.html" 2>/dev/null | head -1)
echo "入口: http://$N1:8080/eurbanpro/index.html → HTTP $ENTRY"
python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/acc_verify.sh" /root/acc_verify.sh >/dev/null 2>&1
R "$N1" --cmd 'sed -i "s/\r$//" /root/acc_verify.sh; bash /root/acc_verify.sh 2>/dev/null | grep -aE "^\[FAIL\]|结果:" | tail -20' 2>/dev/null
echo "=== RESUME 完成 入口=$ENTRY 耗时 $(( ($(date +%s)-T0)/60 )) 分钟 ==="
