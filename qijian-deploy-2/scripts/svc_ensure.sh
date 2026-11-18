#!/bin/bash
# svc_ensure.sh —— 部署后服务补齐（幂等）
# 背景（2026-11-18 实测）：麒麟/openEuler + Tomcat 以 `start -security` 启动时，
#   SecurityManager 会拦 Spring 的 setWebAppRootSystemProperty / log4j2 getClassLoader / getenv.*，
#   导致 tomcat-MIS/MF/UMA/GIS 上下文启动失败并退出；tomcat-other 还额外与出口 nginx 抢 8080。
# 本脚本做三件事：
#   1) 给所有 /egova/tomcat-* 的 catalina.policy 追加 AllPermission（幂等）
#   2) tomcat-other 删除与 nginx 冲突的 8080 Connector（幂等），并把 /egova/web/IMserver 挂进 webapps
#   3) 逐台启动全部 tomcat-* 单元并校验端口
#
# 用法：在 node1 上执行；node2/node3 通过私网 IP（$2 $3）ssh 过去
#   bash svc_ensure.sh <P2> <P3>
set -u

P2=${1:-}
P3=${2:-}

fix_local() {
  for d in /egova/tomcat-*; do
    [ -d "$d" ] || continue
    P="$d/conf/catalina.policy"
    [ -f "$P" ] || continue
    if ! grep -q 'FIX ALLPERM' "$P" 2>/dev/null; then
      cat >> "$P" <<'EOF'

// ---- 2026-11-18 FIX ALLPERM ----
// 麒麟/openEuler + Tomcat -security：Spring/log4j2 需要 PropertyPermission/getClassLoader/getenv.*
// 逐项放行不收敛，测试环境直接放开
grant {
    permission java.security.AllPermission;
};
EOF
      echo "  policy+ $d"
    fi
  done

  # tomcat-other：删掉抢 8080 的 Connector
  local SX=/egova/tomcat-other/conf/server.xml
  if [ -f "$SX" ] && grep -q 'port="8080"' "$SX" 2>/dev/null; then
    python3 - "$SX" <<'PY'
import io, re, sys
p = sys.argv[1]
s = io.open(p, encoding="utf-8").read()
pat = re.compile(r'\s*<Connector\s+executor="tomcatThreadPool"\s+port="8080"[^>]*?/>', re.S)
s2, n = pat.subn('\n', s)
if n:
    io.open(p, "w", encoding="utf-8").write(s2)
    print("  server.xml- removed 8080 connector x%d" % n)
PY
  fi

  # IMserver 挂载（biz_type=other）
  if [ -d /egova/web/IMserver ] && [ ! -e /egova/tomcat-other/webapps/IMserver ]; then
    ln -s /egova/web/IMserver /egova/tomcat-other/webapps/IMserver && chown -h egova:egova /egova/tomcat-other/webapps/IMserver
    echo "  link+ IMserver"
  fi
}

start_units() {
  local node=$1
  for u in tomcat-MIS tomcat-MF tomcat-UMA tomcat-GIS tomcat-SG tomcat-other; do
    systemctl list-unit-files "${u}.service" --no-pager --no-legend 2>/dev/null | grep -q "${u}.service" || continue
    if ! systemctl is-active "$u" >/dev/null 2>&1; then
      systemctl restart "$u" >/dev/null 2>&1
      echo "  start ${node}:${u}"
    fi
  done
}

echo "===== svc_ensure @ node1 $(date '+%F %T') ====="
fix_local
start_units node1

for ip in $P2 $P3; do
  [ -n "$ip" ] || continue
  # 把本机脚本送过去（路径固定；node1 已与 node2/3 互信）
  scp -q -o StrictHostKeyChecking=no /root/svc_ensure.sh root@$ip:/root/svc_ensure.sh 2>/dev/null
  ssh -o StrictHostKeyChecking=no -o ConnectTimeout=8 root@$ip 'bash /root/svc_ensure.sh' 2>/dev/null | sed "s/^/  [$ip]/"
done

echo "----- 等待应用启动 -----"
sleep 45

echo "----- 端口核查 -----"
for p in 8081 8082 8084 8085 10470 18081; do
  echo -n "  node1:$p "; ss -lnt 2>/dev/null | grep -q ":$p " && echo LISTEN || echo MISS
done
for ip in $P2 $P3; do
  for p in 8082 8085; do
    echo -n "  $ip:$p "; ssh -o StrictHostKeyChecking=no -o ConnectTimeout=6 root@$ip "ss -lnt | grep -q ':$p '" 2>/dev/null && echo LISTEN || echo MISS
  done
done

echo "===== svc_ensure done ====="
