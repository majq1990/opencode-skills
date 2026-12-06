#!/bin/bash
# resume_H.sh —— 部署已在跑，从 H（监控）开始接管：监控 → 服务补齐 → env 补丁 → 验收
# 用法：WORKDIR=... LICENSE=... bash scripts/resume_H.sh
set -u
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
WORKDIR=${WORKDIR:-/d/opencode/file/$(date +%F)}
LICENSE=${LICENSE:-172.21.133.146:11113}
mkdir -p "$WORKDIR"
T0=$(date +%s)
elapsed() { echo "累计 $(( ($(date +%s)-T0)/60 )) 分钟"; }
R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }

IP_FILE="$WORKDIR/instances.txt"
P1=$(sed -n '1p' "$IP_FILE" | awk '{print $2}')
P2=$(sed -n '2p' "$IP_FILE" | awk '{print $2}')
P3=$(sed -n '3p' "$IP_FILE" | awk '{print $2}')
N1=$(sed -n '1p' "$IP_FILE" | awk '{print $1}')
N2=$(sed -n '2p' "$IP_FILE" | awk '{print $1}')
N3=$(sed -n '3p' "$IP_FILE" | awk '{print $1}')
echo "$(date +%H:%M:%S) node1 $N1/$P1 node2 $N2/$P2 node3 $N3/$P3"

# ---------- H 监控 ----------
echo "[H] 监控部署..."
RES=TIMEOUT
for i in $(seq 1 90); do
  sleep 120
  FLAG=$(R "$N1" --cmd "if [ -f /egova/log/oneinstall/deploy.flag ]; then cat /egova/log/oneinstall/deploy.flag; else echo NOFLAG; fi" 2>/dev/null | tr -d '\r' | head -1)
  PROCS=$(R "$N1" --cmd "pgrep -c -f '[r]un_deploy_bg' || true" 2>/dev/null | tr -dc '0-9' | head -c2)
  echo "$(date +%H:%M:%S) flag=$FLAG procs=${PROCS:-0} elapsed=$(elapsed)"
  case "$FLAG" in
    done*) RES=done; break;;
    failed*) RES=failed; break;;
  esac
  if [ "$FLAG" = "NOFLAG" ] && [ "${PROCS:-0}" -eq 0 ] && [ "$i" -ge 3 ]; then RES=NOSTART; break; fi
done
echo "部署结果: $RES"

# ---------- H2 服务补齐 ----------
echo "[H2] 服务补齐..."
P "$N1" --cmd "cat > /root/svc_ensure.sh" --input "$SCRIPT_DIR/svc_ensure.sh" >/dev/null
R "$N1" --cmd "sed -i 's/\r$//' /root/svc_ensure.sh; bash /root/svc_ensure.sh $P2 $P3" 2>/dev/null | tail -20

# ---------- H3 env 补丁 ----------
echo "[H3] env 补丁（gisserver 删 NACOS_* / linglong+materials+dex 补 Spring 规范属性）..."
P "$N1" --cmd "cat > /root/patch_env_spring.py" --input "$SCRIPT_DIR/patch_env_spring.py" >/dev/null
P "$N1" --cmd "cat > /root/strip_nacos_args.py" --input "$SCRIPT_DIR/strip_nacos_args.py" >/dev/null
R "$N1" --cmd "for ip in $P2 $P3; do ssh -o StrictHostKeyChecking=no root@\$ip 'cat > /root/patch_env_spring.py' < /root/patch_env_spring.py; ssh -o StrictHostKeyChecking=no root@\$ip 'cat > /root/strip_nacos_args.py' < /root/strip_nacos_args.py; done; echo SENT" 2>/dev/null | tail -1
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P2 'systemctl stop gisserver 2>/dev/null; python3 /root/strip_nacos_args.py /egova/web/egovagisserver/gisserver/gisserver.env 2>&1 | tail -1; systemctl restart gisserver; python3 /root/patch_env_spring.py /egova/apps/basic/linglong/linglong.env /egova/apps/basic/materials/materials.env 2>&1 | tail -2; systemctl restart linglong materials; echo P2_DONE'" 2>/dev/null | grep -E 'STRIP|CLEAN|PATCH|ALREADY|P2_DONE'
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P3 'python3 /root/patch_env_spring.py /egova/apps/basic/dex/dex.env 2>&1 | tail -1; systemctl restart dex; echo P3_DONE'" 2>/dev/null | grep -E 'PATCH|ALREADY|P3_DONE'
sleep 240
elapsed

# ---------- I 验收 ----------
echo "[I] 验收..."
ENTRY=$(R "$N1" --cmd "curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8080/eurbanpro/index.html" 2>/dev/null | tr -dc '0-9' | head -c3)
echo "入口: http://$N1:8080/eurbanpro/index.html → HTTP $ENTRY"
P "$N1" --cmd "cat > /root/acc_verify.sh" --input "$SCRIPT_DIR/acc_verify.sh" >/dev/null
R "$N1" --cmd 'sed -i "s/\r$//" /root/acc_verify.sh; bash /root/acc_verify.sh 2>/dev/null | grep -aE "^\[FAIL\]|^\[WARN\]|结果:" | tail -20' 2>/dev/null | head -20

echo "=== RESUME_H 完成 部署=$RES 入口=$ENTRY 耗时 $(( ($(date +%s)-T0)/60 )) 分钟 ==="
