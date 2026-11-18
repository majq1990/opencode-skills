#!/usr/bin/env bash
# fix_oauth_discovery2.sh —— 给 oauth2.client.discovery=true 的服务补 nacos discovery 开关
#
# 现象（2026-11-19 麒麟实机验证）：
#   linglong / materials / dex / gisserver 单元 active 但端口不监听，反复 restart，
#   journald 无输出（单元 StandardOutput=null）。手工跑 jar 才看到：
#     No qualifying bean of type 'com.alibaba.cloud.nacos.NacosDiscoveryProperties'
# 差异：这 4 个服务 env 带 --oauth2.client.discovery=true（要按服务名发现 egova-admin-service），
#       正常服务（usercenter/workflow…）没有该参数，双方 NACOS_* 业务变量完全一致。
# 修法：给这些 env 追加 Spring Cloud 标准开关（幂等），再重启单元。
#
# 血规则：不要用 ssh + heredoc 嵌套 python 改远端文件（引号会被层层吃掉，静默不生效）。
#         一律「本地写 py → stdin/文件方式落到远端 → python3 执行」。
#
# 用法：bash fix_oauth_discovery2.sh <node1公网IP> <node2私网IP> <node3私网IP>
set -u
N1=${1:?node1 公网IP}
P2=${2:?node2 私网IP}
P3=${3:?node3 私网IP}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }

echo "===== 1. 分发 patch_env.py ====="
P "$N1" --cmd "cat > /root/patch_env.py" --input "$SCRIPT_DIR/patch_env.py" >/dev/null
for ip in "$P2" "$P3"; do
  P "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$ip 'cat > /root/patch_env.py'" --input "$SCRIPT_DIR/patch_env.py" >/dev/null
  echo "  → $ip 已写入"
done

echo "===== 2. node2 打补丁 ====="
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P2 'python3 /root/patch_env.py /egova/apps/basic/linglong/linglong.env /egova/apps/basic/materials/materials.env /egova/apps/basic/dex/dex.env /egova/web/egovagisserver/gisserver/gisserver.env' 2>/dev/null" 2>/dev/null | grep -E 'PATCHED|ALREADY|MISSING'

echo "===== 3. node3 打补丁 ====="
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P3 'python3 /root/patch_env.py /egova/apps/basic/dex/dex.env' 2>/dev/null" 2>/dev/null | grep -E 'PATCHED|ALREADY|MISSING'

echo "===== 4. 重启相关单元 ====="
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P2 'systemctl daemon-reload; systemctl restart linglong materials gisserver 2>/dev/null; echo N2_RESTARTED' 2>/dev/null" 2>/dev/null | grep -E 'N2_RESTARTED'
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P3 'systemctl daemon-reload; systemctl restart dex 2>/dev/null; echo N3_RESTARTED' 2>/dev/null" 2>/dev/null | grep -E 'N3_RESTARTED'

echo "===== 5. 等 240 秒核对端口 ====="
sleep 240
for item in "$P2:10010:linglong" "$P2:10020:materials" "$P2:10040:dex2" "$P3:10040:dex1" "$P2:10120:gisserver"; do
  ip=${item%%:*}; rest=${item#*:}; port=${rest%%:*}; name=${rest#*:}
  n=$(R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$ip 'ss -lnt | grep -c \":$port \"' 2>/dev/null" 2>/dev/null | tr -dc '0-9' | head -c2)
  echo "  $name @ $ip:$port -> ${n:-0}"
done
