#!/usr/bin/env bash
# fix_oauth_discovery.sh —— 给 oauth2.client.discovery=true 的服务补 nacos discovery 开关
# 现象：linglong/materials/dex/gisserver 启动报
#   No qualifying bean of type 'com.alibaba.cloud.nacos.NacosDiscoveryProperties'
# 原因：这些服务启用了 oauth2.client.discovery（要按服务名发现 egova-admin-service），
#       但 env 里只有业务侧 NACOS_* 变量，缺少 Spring Cloud 标准开关，discovery 自动配置没生效。
set -u

add_flags() {
  local envfile=$1
  [ -f "$envfile" ] || { echo "  skip（无文件）$envfile"; return; }
  if grep -q 'SPRING_CLOUD_NACOS_DISCOVERY_ENABLED' "$envfile" 2>/dev/null; then
    echo "  已存在 :: $envfile"; return
  fi
  # 在 JAVA_SERVER_OPTS 字符串末尾追加（保持一行）
  python3 - "$envfile" <<'PY'
import io, re, sys
p = sys.argv[1]
s = io.open(p, encoding="utf-8", errors="replace").read()
add = " --SPRING_CLOUD_NACOS_DISCOVERY_ENABLED=true --SPRING_CLOUD_NACOS_DISCOVERY_SERVER_ADDR=__NACOS__ "
m = re.search(r'NACOS_URL=([0-9\.]+:[0-9]+)', s)
addr = m.group(1) if m else "127.0.0.1:8848"
add = add.replace("__NACOS__", addr)
idx = s.rfind('"')
if idx == -1:
    s = s + add
else:
    s = s[:idx] + add + s[idx:]
io.open(p, "w", encoding="utf-8").write(s)
print("  patched:", p, "addr=", addr)
PY
}

fix_node() { # $1=ip $2..=服务名
  local ip=$1; shift
  for svc in "$@"; do
    local f
    f=$(ssh -o StrictHostKeyChecking=no -o ConnectTimeout=6 root@$ip "find /egova/apps -name '${svc}.env' -o -name '${svc}*.env' 2>/dev/null | head -1" 2>/dev/null | tr -d '\r')
    echo ">>> $svc @ $ip → ${f:-未找到}"
    [ -n "$f" ] || continue
    ssh -o StrictHostKeyChecking=no root@$ip "sed -i 's/\r$//' /tmp/x 2>/dev/null; true" >/dev/null 2>&1
    # 在远端打补丁
    ssh -o StrictHostKeyChecking=no root@$ip "python3 - '$f' <<'PY'
import io, re, sys
p = sys.argv[1]
s = io.open(p, encoding='utf-8', errors='replace').read()
if 'SPRING_CLOUD_NACOS_DISCOVERY_ENABLED' in s:
    print('  already'); raise SystemExit
m = re.search(r'NACOS_URL=([0-9\.]+:[0-9]+)', s)
addr = m.group(1) if m else '127.0.0.1:8848'
add = ' --SPRING_CLOUD_NACOS_DISCOVERY_ENABLED=true --SPRING_CLOUD_NACOS_DISCOVERY_SERVER_ADDR=%s ' % addr
i = s.rfind('\"')
s = (s + add) if i == -1 else (s[:i] + add + s[i:])
io.open(p, 'w', encoding='utf-8').write(s)
print('  patched addr=%s' % addr)
PY" 2>/dev/null
    ssh -o StrictHostKeyChecking=no root@$ip "systemctl restart $svc 2>/dev/null; echo restarted $svc" 2>/dev/null | tail -1
  done
}

echo "===== node2: linglong / materials / gisserver ====="
fix_node 172.21.133.149 linglong materials gisserver
echo
echo "===== node3: dex ====="
fix_node 172.21.133.148 dex

echo
echo "===== 等待 150 秒后核对端口 ====="
sleep 150
echo -n "node2 10010(linglong): "; ssh -o StrictHostKeyChecking=no root@172.21.133.149 'ss -lnt | grep -c ":10010 "' 2>/dev/null | tail -1
echo -n "node2 10020(materials): "; ssh -o StrictHostKeyChecking=no root@172.21.133.149 'ss -lnt | grep -c ":10020 "' 2>/dev/null | tail -1
echo -n "node2 10120(gisserver): "; ssh -o StrictHostKeyChecking=no root@172.21.133.149 'ss -lnt | grep -c ":10120 "' 2>/dev/null | tail -1
echo -n "node3 10040(dex): "; ssh -o StrictHostKeyChecking=no root@172.21.133.148 'ss -lnt | grep -c ":10040 "' 2>/dev/null | tail -1
