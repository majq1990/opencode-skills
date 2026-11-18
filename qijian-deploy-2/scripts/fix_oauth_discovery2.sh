#!/usr/bin/env bash
# fix_oauth_discovery2.sh —— 修「oauth2 discovery / NACOS 参数」两类启动失败
#
# 2026-11-19 麒麟实机验证（结论已更正，勿沿用旧版）：
#
#  A) gisserver（Jetty/GeoServer, JDK11）
#     现象：`UnrecognizedOptionException: Unrecognized option: --NACOS_ENABLED=true`
#     原因：commons-cli 不接受任何 --NACOS_* 参数，而模板给它生成了全套
#     修法：从 gisserver.env 里**删掉** --NACOS_* / --SPRING_CLOUD_NACOS_*
#     实测：删完 16 秒启动，0.0.0.0:10120 在听
#
#  B) linglong / materials（Spring Boot）
#     现象：启动约 120 秒后
#       Field nacosDiscoveryProperties in com.egova.security.NacosNameConfig required a bean of
#       type 'com.alibaba.cloud.nacos.NacosDiscoveryProperties' that could not be found
#     原因：应用侧 NACOS_* 变量没有把 spring.cloud.nacos.discovery.* 打开，
#           discovery 自动配置不生效 → 没有 NacosDiscoveryProperties bean
#     修法：给 env 追加 Spring **规范属性名**（应用不认大写落线写法）：
#       --spring.cloud.nacos.discovery.enabled=true
#       --spring.cloud.nacos.discovery.server-addr=<NACOS_URL 里的 host:port>
#       --spring.cloud.nacos.discovery.namespace=egova
#     实测：加完 10010 在听
#     反例：`--SPRING_CLOUD_NACOS_DISCOVERY_ENABLED=true` 无效（会被应用当未知参数忽略）
#
# 血规则：改远端 env 用「本地写 .py → stdin 落到远端 → python3 执行」，
#         禁止 ssh + heredoc 嵌套（三层引号会静默吃掉脚本，返回 0 却没改）。
#
# 用法：bash fix_oauth_discovery2.sh <node1公网IP> <node2私网IP> [node3私网IP]
set -u
N1=${1:?node1 公网IP}
P2=${2:?node2 私网IP}
P3=${3:-}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }

echo "===== 1. 分发 python 补丁工具 ====="
P "$N1" --cmd "cat > /root/patch_env_spring.py" --input "$SCRIPT_DIR/patch_env_spring.py" >/dev/null
P "$N1" --cmd "cat > /root/strip_nacos_args.py" --input "$SCRIPT_DIR/strip_nacos_args.py" >/dev/null
for ip in "$P2" ${P3:-}; do
  [ -n "$ip" ] || continue
  R "$N1" --cmd "cat /root/patch_env_spring.py | ssh -o StrictHostKeyChecking=no root@$ip 'cat > /root/patch_env_spring.py'; cat /root/strip_nacos_args.py | ssh -o StrictHostKeyChecking=no root@$ip 'cat > /root/strip_nacos_args.py'; echo SENT_$ip" 2>/dev/null | grep -E "SENT_"
done

echo "===== 2. gisserver：删除 NACOS 参数 ====="
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P2 'python3 /root/strip_nacos_args.py /egova/web/egovagisserver/gisserver/gisserver.env' 2>/dev/null" 2>/dev/null | grep -E 'STRIPPED|CLEAN|MISSING'
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P2 'systemctl daemon-reload; systemctl restart gisserver; echo GS_RESTARTED' 2>/dev/null" 2>/dev/null | grep GS_RESTARTED

echo "===== 3. linglong / materials：追加 Spring 规范属性 ====="
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P2 'python3 /root/patch_env_spring.py /egova/apps/basic/linglong/linglong.env /egova/apps/basic/materials/materials.env' 2>/dev/null" 2>/dev/null | grep -E 'PATCHED|ALREADY|MISSING'
R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$P2 'systemctl daemon-reload; systemctl restart linglong materials; echo LL_RESTARTED' 2>/dev/null" 2>/dev/null | grep LL_RESTARTED

echo "===== 4. 等 240 秒核对 ====="
sleep 240
for item in "$P2:10010:linglong" "$P2:10020:materials" "$P2:10120:gisserver"; do
  ip=${item%%:*}; rest=${item#*:}; port=${rest%%:*}; name=${rest#*:}
  n=$(R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$ip 'ss -lnt | grep -c \":$port \"' 2>/dev/null" 2>/dev/null | tr -dc '0-9' | head -c2)
  echo "  $name @ $ip:$port -> ${n:-0}"
done
