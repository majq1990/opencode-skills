#!/bin/bash
# 麒舰部署后验收 · skill 侧权威版本（v1.0，2026-11-18）
#
# 为什么单独存在：oneinstall_v2 仓库里的 i_acceptance_check.sh 曾经有三处误报，
# 2026-11-18 已修，但 skill 侧需要一份「口径正确」的独立实现，
# 避免仓库版本回退或不同版本混用时再次出现假 FAIL。
#
# 三项检查：
#   ① 交付地址可达 —— 元数据里的 login_url 统一改写到「出口 nginx」ip:port 后再 curl
#   ② 端口一致性   —— metadata.server_port ↔ 服务 env 的 --SERVER_PORT / --NETTY_PORT ↔ nginx backend 上游 ↔ 实际监听
#   ③ nacos 注册   —— 必须带 namespaceId 查询（业务服务注册在 ecs space_name，默认 egova）
#
# 用法（在出口 nginx 节点 / 部署主节点上执行）：
#   bash acc_verify.sh
# 远程方式：
#   python scripts/rrun.py put <node1_ip> scripts/acc_verify.sh /root/acc_verify.sh
#   python scripts/rrun.py exec <node1_ip> --cmd 'bash /root/acc_verify.sh'
#
# 可用环境变量覆盖：SELF_IP / OUTLET_PORT / BASE / NGINX_CONF_DIR
# 退出码：0 = 无 FAIL；10 = 存在 FAIL

BASE=${BASE:-/egova/onekey_install/oneinstall_v2}
META=${META:-$BASE/ansible/inventory/metadata.yml}
HOSTS=${HOSTS:-$BASE/ansible/inventory/hosts.yml}
ALLVARS=$BASE/ansible/group_vars/all.yml
NGINX_CONF_DIR=${NGINX_CONF_DIR:-/etc/nginx/conf.d}

SELF_IP=${SELF_IP:-$(hostname -I 2>/dev/null | awk '{print $1}')}
OUTLET_PORT=${OUTLET_PORT:-$(grep -E '^outlet_nginx_port:' "$ALLVARS" 2>/dev/null | awk '{print $2}')}
case "${OUTLET_PORT}" in ''|null) OUTLET_PORT=8080 ;; esac

PASS=0; WARN=0; FAIL=0
ok(){   echo "[PASS] $*"; PASS=$((PASS+1)); }
warn(){ echo "[WARN] $*"; WARN=$((WARN+1)); }
bad(){  echo "[FAIL] $*"; FAIL=$((FAIL+1)); }
info(){ echo "       $*"; }

yqv(){ yq "$1" "$META" 2>/dev/null | sed 's/^"//; s/"$//; s/^null$//'; }

# 把 http://ip[:port]/x、http://<任意IP>[:port]/x、http://ip:port/x 统一改成出口地址
real_url(){
  # 只替换 协议后的 host[:port] 段，兼容 ip / ip:port / 任意 IP 多种写法
  # （2026-11-17 踩坑：旧写法对 http://ip:8080 会残留原端口，拼成 :80808080）
  echo "$1" | sed -E "s#^https?://[^/]+#http://${SELF_IP}:${OUTLET_PORT}#"
}

# 业务端口：收集 *_backend 上游块里出现的所有端口（兼容多 upstream / 多 server）
get_upstream_ports(){
  local t="$1" files=""
  for f in ${NGINX_CONF_DIR}/${t}.upstream ${NGINX_CONF_DIR}/${t}_*.upstream; do
    [ -f "$f" ] && files="$files $f"
  done
  [ -z "$files" ] && { echo ""; return; }
  sed 's/#.*//' $files 2>/dev/null | awk '
    /^[[:space:]]*upstream[[:space:]]/ { blk=$0; next }
    /server[[:space:]]/ && blk ~ /_backend/ {
      if (match($0, /:[0-9]+[[:space:]]*;/)) {
        s=substr($0,RSTART+1,RLENGTH-2); gsub(/[^0-9]/,"",s); printf "%s ", s
      }
    }' | tr ' ' '\n' | grep -E '^[0-9]+$' | sort -u | tr '\n' ' '
}
# 兼容旧调用：返回第一个后端端口
get_upstream_port(){ get_upstream_ports "$1" | awk '{print $1}'; }

echo "=========================================================="
echo " 麒舰部署验收（skill 版） $(date '+%F %T')"
echo " 出口地址: http://${SELF_IP}:${OUTLET_PORT}   元数据: ${META}"
echo "=========================================================="

# ---------- ① 交付地址可达 ----------
echo "----- ① 交付地址可达性 -----"
for key in service microservice; do
  for t in $(yq ".${key} | keys | .[]" "$META" 2>/dev/null); do
    for s in $(yq ".${key}.${t} | keys | .[]" "$META" 2>/dev/null); do
      st=$(yqv ".${key}.${t}.${s}.status")
      [ "$st" = "success" ] || continue
      name=$(yqv ".${key}.${t}.${s}.name"); [ -z "$name" ] && name="$s"
      url=$(yqv ".${key}.${t}.${s}.login_url")
      fpath=$(yqv ".${key}.${t}.${s}.frontend_path")
      if [ -z "$url" ]; then
        if [ -z "$fpath" ]; then info "${name}[${s}]: 无前端入口，跳过"
        else warn "${name}[${s}]: 缺 login_url（模板 ${t}.login_url 未填）"; fi
        continue
      fi
      rurl=$(real_url "$url")
      code=$(curl -sk --max-time 8 -o /dev/null -w '%{http_code}' "$rurl" 2>/dev/null)
      case "$code" in
        200|301|302) ok  "${name}: $rurl → $code" ;;
        401|403)     warn "${name}: $rurl → $code（可达但需登录）" ;;
        000)         bad "${name}: $rurl 连接失败" ;;
        *)           bad "${name}: $rurl → $code（非预期）" ;;
      esac
    done
  done
done

# ---------- ② 端口一致性 ----------
echo "----- ② 端口一致性（metadata / env / upstream / 监听）-----"
for t in $(yq '.microservice | keys | .[]' "$META" 2>/dev/null); do
  for s in $(yq ".microservice.${t} | keys | .[]" "$META" 2>/dev/null); do
    st=$(yqv ".microservice.${t}.${s}.status")
    [ "$st" = "success" ] || continue
    name=$(yqv ".microservice.${t}.${s}.name"); [ -z "$name" ] && name="$s"
    host=$(yqv ".microservice.${t}.${s}.host")
    sip=$(yqv ".microservice.${t}.${s}.ip")
    port=$(yqv ".microservice.${t}.${s}.server_port")
    bpath=$(yqv ".microservice.${t}.${s}.base_path")
    if [ -z "$host" ] || [ -z "$port" ] || [ -z "$bpath" ]; then
      warn "${name}[${s}]: 元数据缺 host/port/base_path，跳过"; continue
    fi
    env_port=$(ansible "$host" -i "$HOSTS" -m shell \
      -a "grep -h -- '--SERVER_PORT=' \$(find ${bpath} -maxdepth 2 -name '*.env' 2>/dev/null) 2>/dev/null | head -1 | grep -oE '[0-9]+'" \
      --timeout 20 2>/dev/null | grep -E '^[0-9]+$' | head -1)
    # netty 类服务（如 httpfileservice）实际监听的是 --NETTY_PORT，不是 --SERVER_PORT：
    # 元数据 10100、env SERVER_PORT=10100，但真实监听 8087，只看前者会误判"未监听"
    netty_port=$(ansible "$host" -i "$HOSTS" -m shell \
      -a "grep -h -- '--NETTY_PORT=' \$(find ${bpath} -maxdepth 2 -name '*.env' 2>/dev/null) 2>/dev/null | head -1 | grep -oE '[0-9]+'" \
      --timeout 20 2>/dev/null | grep -E '^[0-9]+$' | head -1)
    chk=${netty_port:-${env_port:-$port}}
    listening=$(ansible "$host" -i "$HOSTS" -m shell \
      -a "ss -tln 2>/dev/null | awk '{print \$4}' | grep -E ':${chk}\$' | wc -l" \
      --timeout 20 2>/dev/null | grep -E '^[0-9]+$' | tail -1)
    up=$(get_upstream_port "$t")
    ups=$(get_upstream_ports "$t")

    verdict=PASS; detail=""
    if [ -n "$env_port" ] && [ "$env_port" != "$port" ]; then
      verdict=FAIL; detail="$detail env=${env_port}≠metadata=${port}"
    fi
    if [ "${listening:-0}" = "0" ]; then
      verdict=FAIL; detail="$detail 未监听 ${chk}"
    fi
    # 端口一致性：metadata 端口必须出现在该应用的 *_backend upstream 列表里（不再要求"第一个相等"）
    if [ -n "$ups" ]; then
      echo "$ups" | tr ' ' '\n' | grep -qx "$port" || {
        verdict=FAIL; detail="$detail upstream=[${ups}]不含metadata=${port}"; }
    fi
    if [ "$verdict" = "PASS" ]; then
      ok "${name}[${s}]: metadata=${port} env=${env_port:-同}${netty_port:+ netty=${netty_port}} upstream=${up:-同} 监听OK @${sip}"
    else
      bad "${name}[${s}]:${detail} (metadata=${port} env=${env_port:-无}${netty_port:+ netty=${netty_port}} upstream=${up:-无} 监听=${listening:-0})"
    fi
  done
done

# ---------- ③ nacos 注册 ----------
echo "----- ③ nacos 注册断言 -----"
nk=$(yq '.nacos | keys | .[0]' "$META" 2>/dev/null | tr -d '"')
if [ -z "$nk" ] || [ "$nk" = "null" ]; then
  warn "元数据无 nacos 记录，跳过"
else
  nip=$(yqv ".nacos.${nk}.ip"); nport=$(yqv ".nacos.${nk}.port"); nport=${nport:-8848}
  nspace=$(yqv ".nacos.${nk}.space_name"); nspace=${nspace:-egova}
  # nacos 3.2.x 的 admin 接口需要鉴权：只带 serverIdentity 头时 namespace/list 能过，
  # service/list 返回 401 且 totalCount 被误判成 0（2026-12-02 陕西蓝田现场实证：
  # 带 accessToken 查是 11，不带 token 查是 0）。先登录拿 token，失败再回退旧头。
  nuser=$(yqv ".nacos.${nk}.access_key"); npass=$(yqv ".nacos.${nk}.secret_key")
  nauth='serverIdentity: eGovaNacos'
  if [ -n "$nuser" ] && [ -n "$npass" ]; then
    ntoken=$(curl -sk --max-time 8 -X POST "http://${nip}:${nport}/nacos/v3/auth/user/login" \
      -d "username=${nuser}&password=${npass}" 2>/dev/null \
      | sed -n 's/.*"accessToken":"\([^"]*\)".*/\1/p' | head -1)
    [ -n "$ntoken" ] && nauth="accessToken: ${ntoken}"
  fi
  if curl -sk --max-time 8 -H "$nauth" "http://${nip}:${nport}/nacos/v3/admin/core/namespace/list" 2>/dev/null | grep -qE '"code"\s*:\s*0'; then
    ok "nacos 命名空间接口正常"
  else
    bad "nacos 命名空间接口异常（鉴权/控制台未就绪）"
  fi
  # 关键：必须带 namespaceId。不带时默认查 public，业务服务都注册在 space_name 命名空间里
  total=$(curl -sk --max-time 8 -H "$nauth" \
    "http://${nip}:${nport}/nacos/v3/admin/ns/service/list?namespaceId=${nspace}&pageNo=1&pageSize=1" 2>/dev/null \
    | grep -oE '"totalCount"\s*:\s*[0-9]+' | grep -oE '[0-9]+' | head -1)
  total=${total:-0}
  if [ "$total" -gt 0 ]; then
    ok "nacos 服务注册 totalCount=${total}（namespace=${nspace}）"
  else
    warn "nacos 注册 totalCount=0（namespace=${nspace}）—— 先查服务日志有无 'register finished'，再确认 namespace 是否一致"
  fi
fi

echo "=========================================================="
echo " 结果: PASS=${PASS} WARN=${WARN} FAIL=${FAIL}"
echo "=========================================================="
[ "$FAIL" -eq 0 ] && exit 0 || exit 10
