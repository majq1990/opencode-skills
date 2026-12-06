#!/usr/bin/env bash
# auto_deploy.sh v4 — 麒舰全自动采购+部署（2026-11-09 实战固化版）
#
# 用户规则（2026-11-08 生效，覆盖此前所有"智能修复"逻辑）：
#   1. 只下载最新 dl_v2.sh，不折腾本地上传（代码/配置全部来自 dl_v2 下载物）
#   2. 环境安装操作都不跑，直接走下载的脚本
#   3. 下载过程本身长（约 1-2H），不需要介入——脚本只等待，僵死/失败只记录上报
#   4. 配置渲染按周五（2026-11-06）实际跑的数据，不自己猜
#   5. 实际部署由工具跑，只看日志跟踪；遇到问题记录+定位，不人工修理
#
# 固定项：license=172.21.133.146:11113（乌兰察布统一）
# 采购：只系统盘（--disk 默认 200G），无数据盘
# v4 变更（2026-11-08 全天实战定型）：
#   - dl_v2 菜单第 4 位 base_select=2（base+env-base 全量；选 1 漏 zookeeper/kafka/lua-resty）
#   - 渲染 master=主机名（node1/2/3，非 IP；填 IP 菜单反查全 null）
#   - step0 必填 yum 端口；step2 子菜单 0；step3 含出口 nginx 全局参数序列 + y 冗余
#   - 新增 G2 支持软件 CLI 预装（9 类）+ G3 依赖预填（fill_depends.txt）
# v5 变更（2026-11-09 下载血案复盘，v5.1 补 SSH 连杀 30 分钟退出 + pkill 自杀修复，v5.2 拆独立 gate 改 E 驱动重试）：
#   - 存活检测宽模式 pgrep '[d]l_v2\.sh'（绝对/相对路径都认）+ flock 互斥防双跑
#   - 外层真重跑（原来只打印文案不 relaunch）；僵死看门狗：运行中总字节 15 分钟零增长则杀树重跑
#   - 完整性由 E 步解压兜底：E 挂则从 init.log 抠坏包名删包重下（最多 2 轮）；wait_dl() 内层等待 D/E 共用
set -uo pipefail

REGION=${REGION:-cn-wulanchabu}; ZONE=${ZONE:-cn-wulanchabu-c}
IMAGE=${IMAGE:-m-0jl4fem5xgqm8roo9hhq}
VSW=${VSW:-vsw-0jlfj7todyuefm058cws1}
SG=${SG:-sg-0jl01sye88jzlm50c89d}
TYPE=${TYPE:-ecs.e-c1m4.2xlarge}
LICENSE=${LICENSE:-172.21.133.146:11113}
PROJECT=${PROJECT:-faq}
DISK=${DISK:-200}; NODES=${NODES:-3}
# 自动释放（北京时间 ISO 转 UTC；空=不设）例：AUTORELEASE=2026-11-19T12:00:00Z（=11-19 20:00 北京）
AUTORELEASE=${AUTORELEASE:-}
INSTANCE_NAME=${INSTANCE_NAME:-qijian-auto-$(date +%m%d)}
# dl_v2 菜单前三行（OS→版本→架构）；切换 OS 时用环境变量覆盖
DL_MENU_A=${DL_MENU_A:-3}; DL_MENU_B=${DL_MENU_B:-1}; DL_MENU_C=${DL_MENU_C:-1}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKDIR=${WORKDIR:-/d/opencode/file/$(date +%F)}
LOG=$WORKDIR/auto-deploy.log
T0=$(date +%s)

# ---------- 敏感凭据（D15：只做“读取改造”，不再硬编码任何口令/token） ----------
#   ROOT_PASS        ← 环境变量 ROOT_PASS，或 ROOT_PASS_FILE（默认 ~/.qijian/root_pass，权限 600）
#   DINGTALK_WEBHOOK ← 环境变量 DINGTALK_WEBHOOK，或 DINGTALK_WEBHOOK_FILE（默认 ~/.qijian/dingtalk_webhook）
# ⚠️ 代码改造不消除已泄露事实：历史上已出现在脚本、日志、备份里的 root 口令与 webhook token
#    必须立即在钉钉机器人后台重置 access_token，并在服务器侧改 root 密码；轮换不在脚本能力内。
read_secret() { # $1=环境变量值 $2=文件路径；读到第一行非空即返回
  if [ -n "${1:-}" ]; then printf '%s' "$1"; return 0; fi
  if [ -n "${2:-}" ] && [ -r "$2" ]; then
    local v; v=$(head -1 "$2" 2>/dev/null | tr -d '\r\n')
    if [ -n "$v" ]; then printf '%s' "$v"; return 0; fi
  fi
  return 1
}
ROOT_PASS_FILE=${ROOT_PASS_FILE:-$HOME/.qijian/root_pass}
if ! ROOT_PASS=$(read_secret "${ROOT_PASS:-}" "$ROOT_PASS_FILE"); then
  echo "[FATAL] 未配置 root 口令：请 export ROOT_PASS 或写入 $ROOT_PASS_FILE（chmod 600）；拒绝启动" >&2
  exit 2
fi
export QJ_PASS="${QJ_PASS:-$ROOT_PASS}"   # rrun.py 复用同一口令（其内部已无硬编码默认）
DINGTALK_WEBHOOK_FILE=${DINGTALK_WEBHOOK_FILE:-$HOME/.qijian/dingtalk_webhook}
WEBHOOK=$(read_secret "${DINGTALK_WEBHOOK:-}" "$DINGTALK_WEBHOOK_FILE" || true)

while [ $# -gt 0 ]; do case "$1" in
  --region) REGION=$2; shift 2;; --zone) ZONE=$2; shift 2;;
  --disk) DISK=$2; shift 2;; --nodes) NODES=$2; shift 2;;
  --project) PROJECT=$2; shift 2;;
  --instance-name) INSTANCE_NAME=$2; shift 2;;   # O1：chain.py 会传该参数
  --reuse) REUSE=1; shift;;   # 复用 $WORKDIR/instances.txt 已采购实例（断点续跑）
  *) echo "未知参数 $1"; exit 2;; esac; done

# ---------- RUN_ID / RUN_DIR（D1 前置） ----------
# 原先只在 K 段定义，导致 I 段验收日志只能写 WORKDIR、chain.py 读 RUN_DIR 恒 missing。
# 这里前置为幂等默认值（chain.py 通过环境变量 RUN_ID/RUN_DIR 传入时优先用传入值），K 段直接复用。
RUN_ID=${RUN_ID:-$(date +%Y%m%dT%H%M%S)-${INSTANCE_NAME}}
RUN_DIR=${RUN_DIR:-$WORKDIR/runs/$RUN_ID}

mkdir -p "$WORKDIR" "$RUN_DIR"; exec > >(tee -a "$LOG") 2>&1
echo "==== 麒舰全自动部署 $(date '+%F %T') $REGION/$ZONE 盘=${DISK}G 节点=$NODES ===="

is_ip() { echo "$1" | grep -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$'; }
# 钉钉推送：① 用 python 生成纯 ASCII JSON（\uXXXX 转义），彻底规避中文经 shell 传参乱码
#           ② 10 分钟内同内容只推一次，避免重试风暴刷屏
notify() {
  local T="$1" B="$2"
  if [ -z "${WEBHOOK:-}" ]; then
    echo "[notify] 未配置 webhook，跳过推送：$T"; return 0
  fi
  python - "$T" "$B" > "$WORKDIR/_ding.json" <<'PY'
import json, sys
t, b = sys.argv[1], sys.argv[2]
print(json.dumps({"msgtype": "text", "text": {"content": f"#oneinstall {t}\n{b}"}}, ensure_ascii=True))
PY
  local H; H=$(md5sum "$WORKDIR/_ding.json" | cut -d' ' -f1)
  local S="$WORKDIR/.ding_last"
  if [ -f "$S" ]; then
    local L; L=$(cat "$S"); local LT="${L%%|*}" LH="${L#*|}"
    if [ "$LH" = "$H" ] && [ $(( $(date +%s) - LT )) -lt 600 ]; then
      echo "[notify] 跳过重复推送（10 分钟内同内容）：$T"; return 0
    fi
  fi
  echo "$(date +%s)|$H" > "$S"
  curl -s -m 15 -X POST "$WEBHOOK" -H "Content-Type: application/json" --data-binary @"$WORKDIR/_ding.json" >/dev/null
  echo "[notify] $T"
}
die() { notify "【麒舰部署 · $1】" "$2（累计耗时 $(( ($(date +%s)-T0)/60 )) 分钟）"; exit 1; }
R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }
P() { python "$SCRIPT_DIR/rrun.py" stdin "$@"; }
elapsed() { echo "累计 $(( ($(date +%s)-T0)/60 )) 分钟"; }

# ---------- 失败态兜底（D1） ----------
# 非 0 退出时补写 RUN_DIR/chain_state.json（state=已部署-失败），正常结束不写；
# 已存在 chain_state.json（chain.py 写的）时不覆盖，保证编排器状态优先。
DEPLOY_OK=0
write_fail_state() {
  local rc=$?
  [ "${DEPLOY_OK:-0}" = "1" ] && return 0
  [ -n "${RUN_DIR:-}" ] && [ -d "$RUN_DIR" ] || return 0
  local f="$RUN_DIR/chain_state.json"
  [ -f "$f" ] && return 0
  printf '{"state":"已部署-失败","exit_code":%d,"ts":"%s","source":"auto_deploy.sh","run_id":"%s"}\n' \
    "$rc" "$(date '+%F %T')" "${RUN_ID:-}" > "$f" 2>/dev/null || true
  echo "[fatal] 部署异常退出 rc=$rc，已记录失败态 $f"
}
trap write_fail_state EXIT

# ---------- A 预检 ----------
command -v aliyun >/dev/null || die 预检失败 "aliyun-cli 不存在"
python -c "import paramiko" 2>/dev/null || die 预检失败 "python paramiko 未安装"
[ -f "$SCRIPT_DIR/rrun.py" ] || die 预检失败 "缺 rrun.py"
[ -f "$SCRIPT_DIR/fill_depends.txt" ] || die 预检失败 "缺 fill_depends.txt"

# ---------- B 采购（只系统盘；--reuse 复用已购实例断点续跑） ----------
if [ -n "${REUSE:-}" ] && [ -s "$WORKDIR/instances.txt" ]; then
  echo "[B] 复用已有实例（--reuse）"
  N1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d" " -f1); P1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d" " -f2)
  N2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d" " -f1); P2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d" " -f2)
  N3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d" " -f1); P3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d" " -f2)
  IDS=$(cat "$WORKDIR/instance-ids.txt")
  echo "node1 $N1/$P1  node2 $N2/$P2  node3 $N3/$P3"
else
echo "[B] 采购 $NODES 台（系统盘 ${DISK}G，无数据盘）..."
IDS=$(aliyun ecs RunInstances \
  --RegionId "$REGION" --ZoneId "$ZONE" --ImageId "$IMAGE" --InstanceType "$TYPE" \
  --VSwitchId "$VSW" --SecurityGroupId "$SG" \
  --SystemDisk.Category cloud_essd --SystemDisk.Size "$DISK" \
  --InternetMaxBandwidthOut 100 --InternetChargeType PayByTraffic \
  --InstanceChargeType PostPaid --SpotStrategy SpotAsPriceGo --SpotDuration 0 \
  --Password "$ROOT_PASS" --Amount "$NODES" \
  --HostName qijian-node --InstanceName "$INSTANCE_NAME" \
  | python -c 'import json,sys; print(" ".join(json.load(sys.stdin)["InstanceIdSets"]["InstanceIdSet"]))')
[ -n "$IDS" ] || die 采购失败 "RunInstances 无返回"
echo "实例: $IDS"; echo "$IDS" > "$WORKDIR/instance-ids.txt"
for id in $IDS; do aliyun ecs AllocatePublicIpAddress --RegionId "$REGION" --InstanceId "$id" >/dev/null 2>&1 || true; done
# 自动释放：采购完立刻设，避免忘记（失败不阻断，但会记录并推送）
if [ -n "$AUTORELEASE" ]; then
  echo "[B] 设置自动释放：$AUTORELEASE"
  for id in $IDS; do
    aliyun ecs ModifyInstanceAutoReleaseTime --RegionId "$REGION" --InstanceId "$id" \
      --AutoReleaseTime "$AUTORELEASE" >/dev/null 2>&1 \
      && echo "  $id → $AUTORELEASE" || echo "  ⚠️ $id 设置失败"
  done
fi
for i in $(seq 1 40); do
  ST=$(aliyun ecs DescribeInstanceAttribute --RegionId "$REGION" --InstanceId "${IDS%% *}" \
    | python -c 'import json,sys; print(json.load(sys.stdin)["Status"])' 2>/dev/null || echo Pending)
  [ "$ST" = "Running" ] && break; sleep 15
done
sleep 30
IDS_JSON=$(echo "$IDS" | sed 's/ /","/g; s/^/["/; s/$/"]/')
aliyun ecs DescribeInstances --RegionId "$REGION" --InstanceIds "$IDS_JSON" \
  | python -c '
import json,sys
d=json.load(sys.stdin)
for ins in sorted(d["Instances"]["Instance"], key=lambda x:x["InstanceId"]):
    pub=ins.get("PublicIpAddress",{}).get("IpAddress",[]) or ["NOPUB"]
    print(pub[0], ins["VpcAttributes"]["PrivateIpAddress"]["IpAddress"][0])' \
  > "$WORKDIR/instances.txt"
N1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d" " -f1); P1=$(sed -n 1p "$WORKDIR/instances.txt" | cut -d" " -f2)
N2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d" " -f1); P2=$(sed -n 2p "$WORKDIR/instances.txt" | cut -d" " -f2)
N3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d" " -f1); P3=$(sed -n 3p "$WORKDIR/instances.txt" | cut -d" " -f2)
for ip in $N1 $N2 $N3; do is_ip "$ip" || die 采购失败 "公网IP异常: $ip"; done
echo "node1 $N1/$P1  node2 $N2/$P2  node3 $N3/$P3"
fi
elapsed

# ---------- C SSH 基础（公钥 + node1→节点互信；非环境安装，属连接基础） ----------
PUB=$(cat ~/.ssh/id_rsa.pub)
for ip in $N1 $N2 $N3; do
  R "$ip" --cmd "mkdir -p ~/.ssh && chmod 700 ~/.ssh; grep -qF '${PUB:20:40}' ~/.ssh/authorized_keys 2>/dev/null || echo '$PUB' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys" >/dev/null \
    || die SSH失败 "公钥分发 $ip"
done
N1PUB=$(R "$N1" --cmd "[ -f ~/.ssh/id_rsa ] || ssh-keygen -t rsa -b 2048 -N '' -f ~/.ssh/id_rsa >/dev/null 2>&1; cat ~/.ssh/id_rsa.pub" 2>/dev/null | head -1)
for ip in $N1 $N2 $N3; do R "$ip" --cmd "grep -qF '${N1PUB:20:40}' ~/.ssh/authorized_keys 2>/dev/null || echo '$N1PUB' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys" >/dev/null; done
# known_hosts 自指/互指（Host key verification 拒绝是实测坑）
R "$N1" --cmd "ssh-keyscan -T 5 $P1 $P2 $P3 2>/dev/null >> ~/.ssh/known_hosts; ssh -o StrictHostKeyChecking=no root@$P2 true && ssh -o StrictHostKeyChecking=no root@$P3 true && echo MESH_OK" \
  | grep -q MESH_OK || die SSH失败 "node1→node2/3 互信不通"

# ---------- D 下载（规则1/3：官方 dl_v2.sh 全自动，只等待不介入，上限 150 分钟） ----------
# 断点续跑：检测 dl_v2 已在远端运行则跳过启动，直接进入等待（本地脚本死亡不影响远端下载）
# 存活检测用宽模式（相对/绝对路径都认）+ flock 互斥防双跑（2026-11-09 双写坏包教训）
dl_alive() { R "$N1" --cmd "pgrep -f '[d]l_v2\.sh' >/dev/null && echo R || echo D" 2>/dev/null | head -1; }
launch_dl() { # 真重跑：flock 互斥 + setsid 完全脱离 SSH 会话（2026-11-10 血规则：不脱离会被通道回收打断）
  OUT=$(R "$N1" --cmd "cd /root && setsid nohup flock -n /root/dl_v2.lock bash dl_v2.sh < /root/dl_input.txt > /root/dl_run.log 2>&1 & sleep 3; pgrep -f '[d]l_v2\.sh' >/dev/null && echo LAUNCHED || echo NOT_STARTED" 2>/dev/null | grep -E 'LAUNCHED|NOT_STARTED' | head -1)
  echo "  dl_v2 启动结果: ${OUT:-NO_ECHO}"
  [ "$OUT" = "LAUNCHED" ] && echo "  dl_v2 存活确认（已脱离会话）" || echo "  ⚠️ dl_v2 未见存活（锁被占或启动失败），下一轮重试"
}
DL_STATE=$(dl_alive)
if [ "$DL_STATE" = "R" ]; then
  echo "[D] 检测到 dl_v2 已在远端运行，跳过启动，转入等待"
else
echo "[D] 服务器获取最新 dl_v2.sh 并启动官方下载（预计 1-2H，不介入）..."
R "$N1" --cmd "cd /root && curl -sL -m 60 -o dl_v2.sh http://oneops.egova.com.cn:8093/one/v2/dl_v2.sh && chmod +x dl_v2.sh && ls -l dl_v2.sh" | grep -q dl_v2.sh \
  || die 资源下载失败 "dl_v2.sh 下载失败"
# wget 会长连接僵死：.wgetrc 只加"下载参数级"超时让 wget 自行重试（非人工介入）
printf 'timeout = 30\ndns_timeout = 30\nread_timeout = 30\nconnect_timeout = 20\ntries = 10\nretry_connrefused = on\nwaitretry = 5\n' > "$WORKDIR/wgetrc"
P "$N1" --cmd "cat > /root/.wgetrc" --input "$WORKDIR/wgetrc" >/dev/null
# 菜单顺序（源码级确认）：OS→版本→架构(1=x86/2=arm)→base_select→script_select
# 第 4 位 base_select=2（base+env-base 全量）：缺它则 env-common-bin(zookeeper/kafka)、
# env-tools-script(lua-resty)、env-security-toolbox 三包不下载，部署必挂（2026-11-08 教训）
printf '%s\n' "$DL_MENU_A" "$DL_MENU_B" "$DL_MENU_C" > "$WORKDIR/dl_input.txt"
# D15：包下载账号口令同样不再写死（DL_PASS 未配置时沿用 root 口令，保持历史行为）
DL_USER=${DL_USER:-majianquan}
DL_PASS_FILE=${DL_PASS_FILE:-$HOME/.qijian/dl_pass}
DL_PASS=$(read_secret "${DL_PASS:-}" "$DL_PASS_FILE" || true)
[ -n "${DL_PASS:-}" ] || DL_PASS="$ROOT_PASS"
printf '2\n2\n\n%s\n%s\n%s\n0\n' "$DL_USER" "$DL_PASS" "$PROJECT" >> "$WORKDIR/dl_input.txt"
chmod 600 "$WORKDIR/dl_input.txt" 2>/dev/null || true
P "$N1" --cmd "cat > /root/dl_input.txt" --input "$WORKDIR/dl_input.txt" >/dev/null
rm -f "$WORKDIR/dl_input.txt" 2>/dev/null || true   # D15：上传后即删除本地明文输入（远端文件供 dl_v2 读取）
# 官方 dl_v2.sh 前台执行；SSH 断连风险用本地后台承接（远端前台保证 stdin 正常）
launch_dl
fi
DL_OK=0
STALL=0; LAST_BYTES=0; EMPTY=0
wait_dl() { # 内层等待（D 与 E 重试共用）：ST=D 时返回；看门狗 15 分钟零增长杀树，SSH 30 分钟空回包自杀
  for i in $(seq 1 24); do
    sleep 300
    R=$(R "$N1" --cmd "pgrep -f '[d]l_v2\.sh' >/dev/null && echo R || echo D; ls /root/*.tar.gz 2>/dev/null | wc -l; du -cb /root/*.tar.gz 2>/dev/null | tail -1 | cut -f1" 2>/dev/null | head -3)
    ST=$(echo "$R" | sed -n 1p); N=$(echo "$R" | sed -n 2p); BYTES=$(echo "$R" | sed -n 3p)
    echo "$(date +%H:%M:%S) round=$round dl=$ST pkgs=$N bytes=${BYTES:-?} elapsed=$(elapsed)"
    # 僵死看门狗：运行中但总字节连续 3 轮（15 分钟）零增长 → 杀整棵树，外层真重跑（2026-11-09 两次僵死教训）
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
    # SSH 连杀：连续 6 轮（30 分钟）空回包说明 sshd/网络已死，死循环等无意义，直接报错退出
    if [ -z "${ST:-}" ] && [ -z "${N:-}" ]; then
      EMPTY=$((EMPTY+1))
    else
      EMPTY=0
    fi
    [ "$EMPTY" -ge 6 ] && die SSH失败 "node1 连续 30 分钟无响应（sshd 可能挂死，参考 pitfall 用 aliyun ecs RebootInstance 重置）"
    [ "$ST" = "D" ] && break
  done
} # wait_dl 结束
# 外层重试（真重跑）：僵死/退出 → 杀树 + launch_dl() 拉起，直到包齐
for round in $(seq 1 12); do
  wait_dl
  N=$(R "$N1" --cmd "ls /root/*.tar.gz 2>/dev/null | wc -l" 2>/dev/null | head -1)
  # （独立 gzip gate 已移除：完整性由 E 步解压兜底，2026-11-09 用户定）
  if [ "${N:-0}" -ge 30 ] && [ "$ST" = "D" ]; then DL_OK=1; break; fi
  if [ "$ST" = "R" ]; then echo "$(date +%H:%M:%S) 仍在下载中，继续等"; continue; fi
  [ "$ST" = "D" ] && { echo "$(date +%H:%M:%S) round=$round 下载未完成（pkgs=$N），真重跑 dl_v2"; launch_dl; }
done
[ "$DL_OK" = 1 ] || die 资源下载失败 "多轮重试后仍未完成，检查 /root/dl.log 定位"
# 完整性断言：env 组三包必须在（base_select=2 的产物）
MISS_PKG=""
for p in oneinstall_v2-env-common-bin oneinstall_v2-env-tools-script oneinstall_v2-env-security-toolbox; do
  R "$N1" --cmd "ls /root/${p}*.tar.gz >/dev/null 2>&1 && echo HAS || echo NO" 2>/dev/null | grep -q HAS || MISS_PKG="$MISS_PKG $p"
done
[ -z "$MISS_PKG" ] || die 资源下载失败 "env 组包缺失:$MISS_PKG（dl_v2 base_select 应为 2）"
echo "下载完成（env 组三包齐）"; elapsed

# ---------- E 部署工具初始化（异步发起 + 轮询，避免本地 SSH 读超时误判） ----------
echo "[E] 部署工具初始化（oneinstall_v2.sh，异步执行）..."
E_ROUND=0
while true; do
  R "$N1" --cmd "cd /root && setsid nohup timeout 1800 bash oneinstall_v2.sh < /dev/null > /root/init.log 2>&1 & sleep 5; echo E_LAUNCHED" 2>/dev/null | grep -q E_LAUNCHED && echo "  init 已发起"
  E_IDLE=0
  for i in $(seq 1 60); do
    sleep 30
    ST=$(R "$N1" --cmd "pgrep -f '[o]neinstall_v2\.sh' >/dev/null && echo RUN || echo IDLE" 2>/dev/null | grep -E 'RUN|IDLE' | head -1)
    if [ "$ST" = "IDLE" ]; then E_IDLE=$((E_IDLE+1)); else E_IDLE=0; fi
    # 连续两轮空闲 = 进程确已结束
    [ "$E_IDLE" -ge 2 ] && break
    [ $((i % 6)) -eq 0 ] && echo "  init 运行中（$(elapsed)）"
  done
  [ "$(R "$N1" --cmd "[ -f /egova/onekey_install/oneinstall_v2/install.sh ] && echo YES || echo NO" 2>/dev/null | grep -c YES)" = "1" ] && break
  FAIL_PKG=$(R "$N1" --cmd "grep '失败' /root/init.log 2>/dev/null | grep -o 'oneinstall_v2[^ ]*\.tar\.gz' | head -1" 2>/dev/null | grep tar.gz | head -1 || true)
  echo "[E] 初始化失败，坏包定位：${FAIL_PKG:-未知}（init.log 为准）"
  [ -z "${FAIL_PKG:-}" ] && die 初始化失败 "oneinstall_v2.sh 未产出 install.sh 且定位不到坏包（查看 /root/init.log 定位）"
  [ "$E_ROUND" -ge 2 ] && die 初始化失败 "坏包反复出现:$FAIL_PKG（源站文件可能变更，需人工介入）"
  R "$N1" --cmd "cd /root && rm -f $FAIL_PKG && echo REMOVED" >/dev/null 2>&1
  E_ROUND=$((E_ROUND+1))
  launch_dl
  ST=X; while [ "$ST" != "D" ]; do wait_dl; done
done
echo "[E] 初始化完成"; elapsed

# ---------- F 配置渲染（规则4：按 2026-11-06 周五实际部署数据，不自己猜） ----------
# 周五实测（2026-11-07 凌晨实查 + 2026-11-08 源码级确认）：
#   - hosts.master 存【主机名】（node1/2/3）——install 菜单经 get_ip_by_host 反查 IP 显示；
#     填 IP 字面量会导致反查落空、节点分配菜单全显示 null（2026-11-08 踩坑）
#   - 分配：node1=DB+中间件集中；node2=GIS+轻业务微服务；node3=核心业务
#   - 出口 nginx：部署时通过全局参数菜单选 node1 配置（install 3 序列内置 1→1→1 完成）
#   - license 周五已填 172.21.133.146:11113（固定）
echo "[F] 配置渲染（周五实际数据）..."
OI=/egova/onekey_install/oneinstall_v2
R "$N1" --cmd "OI=$OI; export PATH=\$OI/src/bin:\$PATH; which yq >/dev/null 2>&1 || echo NO_YQ; ls \$OI/install.sh >/dev/null && echo OI_OK" | tail -1 > "$WORKDIR/yq_check.txt"
if grep -q NO_YQ "$WORKDIR/yq_check.txt"; then
  # 规则2 边界：yq 是 install.sh 的硬依赖（无它菜单都起不来），官方未自带，此处仅获取二进制
  R "$N1" --cmd "curl -sL -m 120 -o /usr/local/bin/yq https://github.com/mikefarah/yq/releases/download/v4.44.3/yq_linux_amd64 && chmod 755 /usr/local/bin/yq && yq --version | head -1" \
    | grep -q yq || die 渲染失败 "yq 获取失败"
fi
printf 'P1=%s\nP2=%s\nP3=%s\nLICENSE=%s\n' "$P1" "$P2" "$P3" "$LICENSE" > "$WORKDIR/render.env"
cat > "$WORKDIR/render.friday.txt" << REND
#!/usr/bin/env bash
# 渲染 — 按 2026-11-06 周五实际部署数据
# 注意：故意不用 set -e —— install.sh 的 inventory 会随版本增删 key，
#       单个 yq 失败不应中断整轮渲染（2026-11-17 教训：set -e 让渲染提前退出但服务端部署照样在跑）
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
# 周五实际分配（master=主机名 node1/2/3，经 get_ip_by_host 反查显示）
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
# 周五从节点：核心/用户中心/星桥 各 1 从（在周五的"业务微服务"节点上）
try yq -i '.ip_web_eurbanpro.hosts.slave = ["node2"]' \$INV/eurbanpro_multi_server.yml
try yq -i '.ip_web_usercenter.hosts.slave = ["node2"]' \$INV/eurbanpro_multi_server.yml
try yq -i '.ip_web_dex.hosts.slave = ["node2"]' \$INV/eurbanpro_multi_server.yml
# 出口 nginx：部署时通过全局参数菜单选 node1 配置（install 3 序列内置 1→1→1 完成）
try yq -i '.egova_license_url = "'"\$LICENSE"'"' \$ALL
echo "RENDER_ERRS=\$ERRS"
echo RENDER_OK
REND
P "$N1" --cmd "cat > /root/render.env" --input "$WORKDIR/render.env" >/dev/null
P "$N1" --cmd "cat > /root/render.friday.txt" --input "$WORKDIR/render.friday.txt" >/dev/null
RENDER_OUT=$(R "$N1" --cmd "bash /root/render.friday.txt" 2>&1)
echo "$RENDER_OUT" | grep -E 'RENDER_ERRS|RENDER_OK' | tail -2
# 以「hosts.yml 里三台私网 IP 是否真的写进去」为准，而不是某个魔法字符串
# （2026-11-19 教训：内联 yq 表达式经 PowerShell/ssh 多层引号会被吃掉，回读恒为空 → 误判渲染失败）
P "$N1" --cmd "cat > /root/render_check.sh" --input "$SCRIPT_DIR/render_check.sh" >/dev/null
CHKOUT=$(R "$N1" --cmd "sed -i 's/\r$//' /root/render_check.sh; bash /root/render_check.sh" 2>/dev/null)
RENDER_CHECK=$(echo "$CHKOUT" | grep '^HOSTS=' | cut -d= -f2- | tr -d '\r')
LIC_CHECK=$(echo "$CHKOUT" | grep '^LICENSE=' | cut -d= -f2- | tr -d '\r')
echo "hosts.yml 三台: $RENDER_CHECK ; license: ${LIC_CHECK:-空}"
[ "$RENDER_CHECK" = "$P1,$P2,$P3" ] || die 渲染失败 "hosts.yml IP 未写对（实际:${RENDER_CHECK:-空} 期望:$P1,$P2,$P3）"
if [ -z "$LIC_CHECK" ] || [ "$LIC_CHECK" = '""' ]; then
  echo "  ⚠️ license 为空，补写 $LICENSE"
  R "$N1" --cmd "printf 'LICENSE=$LICENSE\n' > /egova/render.env; export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH; yq -i '.egova_license_url = \"$LICENSE\"' /egova/onekey_install/oneinstall_v2/ansible/group_vars/all.yml; grep '^egova_license_url' /egova/onekey_install/oneinstall_v2/ansible/group_vars/all.yml" 2>/dev/null | tail -1
fi
# outlet_nginx_ip 必须非空，否则 install.sh 的 ensure_global_config 会抢走 stdin 去交互配置，
# 后台部署直接起不来（2026-11-19 openEuler 实测踩坑）
OUTLET=$(R "$N1" --cmd "export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH; yq -r '.outlet_nginx_ip // \"\"' /egova/onekey_install/oneinstall_v2/ansible/group_vars/all.yml | tr -d '\"'" 2>/dev/null | tr -d '\r' | head -1)
if [ -z "$OUTLET" ]; then
  echo "  ⚠️ outlet_nginx_ip 为空，补写 $P1"
  R "$N1" --cmd "export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH; yq -i '.outlet_nginx_ip = \"$P1\"' /egova/onekey_install/oneinstall_v2/ansible/group_vars/all.yml; grep '^outlet_nginx_ip' /egova/onekey_install/oneinstall_v2/ansible/group_vars/all.yml" 2>/dev/null | tail -1
fi
echo "渲染完成（周五实际分配）"; elapsed

# ---------- G install.sh 0/1/2 + 3 触发（规则5：工具跑，只看日志；遇错记录上报不修） ----------
# 菜单交互（2026-11-08 源码级确认）：
#   step0 本地源：输完 0 后必填 yum 端口（7777；被占则 7778）——缺输入会死循环刷屏 26 万次
#   step2 增服务器：子菜单 0=添加并执行免密；喂 q 会"输入错误"后核心转储
#   step3 部署：先被强制跳全局参数（出口 nginx 未配置时）→ 1→1→1 选 node1 → q 退出 → 3 重进部署
#           → 2→1→y×N（y 冗余确认，覆盖依赖配置各决策点）
run_step() { # $1=步号 $2=输入 $3=超时秒（异步发起 + 轮询进程，避免本地读超时误判）
  echo "[G] install step$1 ..."
  printf '%s\n' "$2" > "$WORKDIR/step$1.txt"
  P "$N1" --cmd "cat > /root/step$1.txt" --input "$WORKDIR/step$1.txt" >/dev/null
  R "$N1" --cmd "cd /egova/onekey_install/oneinstall_v2 && setsid nohup timeout $3 bash install.sh < /root/step$1.txt > /root/step$1.log 2>&1 & sleep 5; pgrep -f '[i]nstall\.sh' >/dev/null && echo LAUNCHED || echo NOT_STARTED" 2>/dev/null | grep -E 'LAUNCHED|NOT_STARTED' | head -1 | sed "s/^/  step$1 /"
  local idle=0 i
  for i in $(seq 1 100); do
    sleep 30
    local st
    st=$(R "$N1" --cmd "pgrep -f '[i]nstall\.sh' >/dev/null && echo RUN || echo IDLE" 2>/dev/null | grep -E 'RUN|IDLE' | head -1)
    if [ "$st" = "IDLE" ]; then idle=$((idle+1)); else idle=0; fi
    [ "$idle" -ge 2 ] && break
    [ $((i % 4)) -eq 0 ] && echo "  step$1 运行中（$(elapsed)）"
  done
  echo "  step$1 结束（$(elapsed)）"
  elapsed
}
YUM_PORT=7777
R "$N1" --cmd "ss -tln 2>/dev/null | grep -q ':7777 ' && echo USED || echo FREE" 2>/dev/null | grep -q USED && YUM_PORT=7778
echo "  yum 端口: $YUM_PORT"
run_step 0 "0
$YUM_PORT" 1500
run_step 1 "1" 2400
run_step 2 "2
0" 900
# 独立验证：本地源 repodata + 三台免密（不看 install rc）
R "$N1" --cmd "ls /egova/opt/repo/kylin/V10/repodata/ >/dev/null 2>&1 && echo REPO_OK || echo REPO_FAIL" 2>/dev/null | grep -q REPO_OK \
  || echo "  ⚠️ 本地源 repodata 未见，查看 /root/step0.log 定位"
for h in $P2 $P3; do
  R "$N1" --cmd "timeout 8 ssh -o StrictHostKeyChecking=no -o ConnectTimeout=6 root@$h hostname" 2>/dev/null | grep -q qijian-node \
    && echo "  免密 OK $h" || echo "  ⚠️ 免密 FAIL $h（查看 /root/step2.log 定位）"
done

# ---------- G1 三件套（pitfall 24①，2026-11-19 实测：不做必挂） ----------
# 不规范化 os-release → ansible_distribution 是 "Kylin Linux Advanced Server"，
# 而角色里判断的是 kylin_x86 → openresty 被静默 skip → nginx 角色报
# "Destination directory /usr/local/openresty/nginx/conf does not exist" → 整轮 failed。
echo "[G1] 三件套：os-release 规范化 + 本地源分发 + 校验"
for h in $P2 $P3; do
  R "$N1" --cmd "scp -q -o StrictHostKeyChecking=no /etc/os-release root@$h:/etc/os-release && echo OSREL_OK_$h" 2>/dev/null | grep -q OSREL_OK || echo "  ⚠️ os-release 同步失败 $h"
  R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$h 'mkdir -p /etc/yum.repos.d/backup && mv /etc/yum.repos.d/*.repo /etc/yum.repos.d/backup/ 2>/dev/null; true' ; scp -q -o StrictHostKeyChecking=no /etc/yum.repos.d/egova-oneinstall-local.repo root@$h:/etc/yum.repos.d/ && echo REPO_OK_$h" 2>/dev/null | grep -q REPO_OK || echo "  ⚠️ 本地源分发失败 $h"
  R "$N1" --cmd "ssh -o StrictHostKeyChecking=no root@$h 'yum clean all >/dev/null 2>&1; yum makecache >/dev/null 2>&1; yum list available 2>/dev/null | grep -c openresty'" 2>/dev/null | tail -1 | sed "s/^/  $h openresty 可选包数: /"
done
DIST=$(R "$N1" --cmd "export PATH=/egova/onekey_install/oneinstall_v2/src/bin:\$PATH; cd /egova/onekey_install/oneinstall_v2/ansible && ansible -i inventory/hosts.yml all -m setup -a 'filter=ansible_distribution' 2>/dev/null | grep -c 'kylin_x86'" 2>/dev/null | tr -dc '0-9' | head -c2)
echo "  ansible_distribution=kylin_x86 的节点数: ${DIST:-0}/3"
[ "${DIST:-0}" = "3" ] || echo "  ⚠️ 三台 os-release 未统一，openresty 可能仍被 skip"
elapsed

# ---------- G2 支持软件预装（CLI 通道：i_software.sh <type> <host>，唯一交互=y） ----------
# 依赖配置是设计内人工决策环节；预装+预填把交互压缩为纯 y（2026-11-08 定型）
echo "[G2] 支持软件 CLI 预装（9 类）..."
SUPPORT_CMD='export PATH=/egova/onekey_install/oneinstall_v2/src/bin:$PATH; cd /egova/onekey_install/oneinstall_v2/shell/tools'
for sw in "mysql:node1" "redis:node1" "redis:node3" "nacos:node1" "TDengine:node1" "TDengine3:node2" "zookeeper:node3" "kafka:node3" "postgresql:node1"; do
  T=${sw%%:*}; H=${sw##*:}
  echo "  >>> $T @ $H"
  P "$N1" --cmd "$SUPPORT_CMD && echo y | timeout 2400 bash i_software.sh $T $H > /root/sw_$T_$H.log 2>&1; echo RC=\$?" >/dev/null 2>&1
  R "$N1" --cmd "grep -cE 'failed=1|安装失败' /root/sw_$T_$H.log 2>/dev/null | head -1" 2>/dev/null | grep -q '^0$' \
    && echo "    ✅ $T@$H" || echo "    ⚠️ $T@$H 有失败（查看 /root/sw_$T_$H.log 定位）"
done

# ---------- G3 依赖预填（yq 动态读 metadata 实例 key → depends.depend_key） ----------
echo "[G3] 依赖预填（microservice_template → metadata）..."
P "$N1" --cmd "cat > /root/fill_depends.txt" --input "$SCRIPT_DIR/fill_depends.txt" >/dev/null
R "$N1" --cmd "bash /root/fill_depends.txt" 2>/dev/null | grep -E "FILLED=|STILL_MISS" | tail -3

# step3：触发部署
# 2026-11-19 教训：不要再靠「模拟菜单按键」驱动 step3 —— 新版菜单在「依赖配置子菜单」里循环，
# 喂进去的 y 会被当成无效输入，白等到超时也部署不了。官方自带非交互入口：
#   deploy_noninteractive.sh <产品线> <部署方式>    2=麒舰平台微服务 1=分布式
# 它固定 3→产品线→部署方式，再灌 YES_COUNT 个 y，后台跑 run_deploy_bg.sh。
echo "[G4] 用官方非交互入口触发部署（deploy_noninteractive.sh 2 1）..."
R "$N1" --cmd "cd /egova/onekey_install/oneinstall_v2 && setsid nohup env YES_COUNT=200 bash deploy_noninteractive.sh 2 1 > /root/deploy_ni.log 2>&1 & sleep 20; pgrep -af '[i]nstall\.sh|[r]un_deploy_bg' | head -3" 2>/dev/null | head -5
sleep 30
R "$N1" --cmd "ls -t /egova/log/oneinstall/deploy_2026*.log 2>/dev/null | head -1" 2>/dev/null | tail -1

# ---------- H 部署监控（规则5：只看日志，不修；上限 3H） ----------
echo "[H] 监控后台部署（只读日志）..."
DEPLOY_ENDED=0
for i in $(seq 1 60); do
  sleep 180
  R=$(R "$N1" --cmd "L=\$(ls -t /egova/log/oneinstall/deploy_2026*.log 2>/dev/null | grep -v summary | head -1); date +%H:%M; grep -c '部署主体结束' \$L 2>/dev/null; grep -c 'failed=[1-9]' \$L 2>/dev/null" 2>/dev/null | head -3)
  T=$(echo "$R" | sed -n 1p); E=$(echo "$R" | sed -n 2p); F=$(echo "$R" | sed -n 3p)
  echo "$(date +%H:%M:%S) srv=$T ended=$E bad_recap=$F elapsed=$(elapsed)"
  [ "${E:-0}" -ge 1 ] && { DEPLOY_ENDED=1; break; }
done
FINAL=$(R "$N1" --cmd "L=\$(ls -t /egova/log/oneinstall/deploy_2026*.log | grep -v summary | head -1); echo L=\$L; grep -A1 'PLAY RECAP' \$L | grep -E '^node' | head -4; grep -E '安装失败|部署失败|部署完成' \$L | head -4" 2>/dev/null)
echo "$FINAL"

# ---------- H2 服务补齐（Tomcat 传统应用；2026-11-18 实测必需） ----------
# 背景：-security 模式 + SecurityManager 会让 tomcat-MIS/MF/UMA/GIS 启动即退出；
#       tomcat-other 还与出口 nginx 抢 8080。此步幂等，跑完再验收。
echo "[H2] 服务补齐（catalina.policy 放行 + 冲突端口清理 + Tomcat 拉起）..."
if [ -f "$SCRIPT_DIR/svc_ensure.sh" ]; then
  python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/svc_ensure.sh" /root/svc_ensure.sh >/dev/null 2>&1
  R "$N1" --cmd "sed -i 's/\r\$//' /root/svc_ensure.sh; bash /root/svc_ensure.sh $P2 $P3" 2>/dev/null | tail -25
else
  echo "  ⚠️ 缺 svc_ensure.sh，跳过（Tomcat 可能未起）"
fi
elapsed

# ---------- H3 oauth2 discovery 服务补齐（2026-11-19 实测） ----------
# linglong/materials/dex/gisserver 的 env 带 --oauth2.client.discovery=true，
# 但缺 Spring Cloud 标准 nacos discovery 开关 → 启动报
# No qualifying bean of type 'com.alibaba.cloud.nacos.NacosDiscoveryProperties' → 端口永不监听。
echo "[H3] oauth2 discovery 服务补齐..."
if [ -f "$SCRIPT_DIR/fix_oauth_discovery2.sh" ]; then
  python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/fix_oauth_discovery2.sh" /root/fix_oauth.sh >/dev/null 2>&1
  R "$N1" --cmd "sed -i 's/\r$//' /root/fix_oauth.sh; bash /root/fix_oauth.sh $P2 $P3" 2>/dev/null | tail -15
else
  echo "  ⚠️ 缺 fix_oauth_discovery2.sh，跳过"
fi
elapsed

# ---------- I 验收 ----------
sleep 120
ENTRY=$(R "$N1" --cmd "curl -s -o /dev/null -w '%{http_code}' -m 8 http://127.0.0.1:8080/eurbanpro/index.html" 2>/dev/null | head -1)
echo "入口验收: http://$N1:8080/eurbanpro/index.html → HTTP $ENTRY"
# skill 侧权威验收（三项：入口可达 / 端口一致性 / nacos 注册带 namespaceId）
# 注意：上传后必须转 LF，否则远端 bash 直接 $'\r': command not found
ACCLINE="(未执行)"
if [ -f "$SCRIPT_DIR/acc_verify.sh" ]; then
  echo "[I2] 运行 skill 验收脚本 acc_verify.sh ..."
  python "$SCRIPT_DIR/rrun.py" put "$N1" "$SCRIPT_DIR/acc_verify.sh" /root/acc_verify.sh >/dev/null 2>&1
  ACC=$(R "$N1" --cmd 'sed -i "s/\r$//" /root/acc_verify.sh; bash /root/acc_verify.sh' 2>/dev/null)
  # D1：主写入 RUN_DIR（chain.py check_acceptance 读这里）；再 cp 一份到 WORKDIR 兼容旧流程
  echo "$ACC" > "$RUN_DIR/acceptance_skill.log"
  cp -f "$RUN_DIR/acceptance_skill.log" "$WORKDIR/acceptance_skill.log" 2>/dev/null || true
  echo "$ACC" | grep -aE '^\[FAIL\]|结果:' | tail -20
  ACCLINE=$(echo "$ACC" | grep -a '结果:' | tail -1 | tr -d '\r')
  echo "验收摘要: $ACCLINE"
fi
echo "$FINAL" > "$WORKDIR/final_recap.txt"

# ---------- J 总结 ----------
ELAPSED_MIN=$(( ($(date +%s)-T0)/60 ))
cat > "$WORKDIR/SUMMARY.md" << EOF
# 麒舰全自动部署（$(date '+%F %T')）
总耗时：$ELAPSED_MIN 分钟（采购→下载→初始化→渲染→预装→部署→验收）
实例：$IDS（$REGION/$ZONE 抢占式，系统盘 ${DISK}G 无数据盘）
公网：$N1 $N2 $N3；私网：$P1 $P2 $P3
License：$LICENSE（固定）
部署日志：/egova/log/oneinstall/deploy_*.log（最新）
验收：入口 HTTP $ENTRY
验收摘要：$ACCLINE
结束状态：$(echo "$FINAL" | head -5)
EOF
notify 【麒舰自动部署 · 完成】 "总耗时 $ELAPSED_MIN 分钟；入口 HTTP $ENTRY；详见 SUMMARY.md"
echo "==== 结束：$WORKDIR/SUMMARY.md ===="

# ---------- K 部署后闭环（A 链：探测 → 包归属 → 部署记录） ----------
# 受控追加：不改上面的部署/验收/退出码语义。
#   - 只有显式设置 PROBE_SCANNER + PROBE_NODES 才跑版本探测；probe 失败只记录，不判部署失败
#   - probe 一律 --dry-run（不写矩阵）；包归属也只做 dry-run 推导（写表唯一出口是 update_aitable）
#   - 部署记录默认只写本地 md；RECORD_DOC=1 才尝试发布（还需 approval + SECOPS_PUBLISH=1）
#   - 本段末尾 true 保持脚本原退出码（原最后一条命令是 echo，退出码 0）
# D1：RUN_ID/RUN_DIR 已在脚本前部定义并 mkdir；这里只做幂等复用，不重复覆盖
RUN_ID=${RUN_ID:-$(date +%Y%m%dT%H%M%S)-${INSTANCE_NAME}}
RUN_DIR=${RUN_DIR:-$WORKDIR/runs/$RUN_ID}
mkdir -p "$RUN_DIR" 2>/dev/null || true
# RUN_DIR 隔离 instances：同一天第二次部署不覆盖共享文件（只复制，不改原文件）
if [ -s "$WORKDIR/instances.txt" ] && [ ! -s "$RUN_DIR/instances.txt" ]; then
  cp "$WORKDIR/instances.txt" "$RUN_DIR/instances.txt" 2>/dev/null || true
fi
if [ -s "$WORKDIR/instance-ids.txt" ] && [ ! -s "$RUN_DIR/instance-ids.txt" ]; then
  cp "$WORKDIR/instance-ids.txt" "$RUN_DIR/instance-ids.txt" 2>/dev/null || true
fi

echo "[K] 部署后闭环 RUN_ID=$RUN_ID RUN_DIR=$RUN_DIR"

# D9：A1 产物清单 manifest.tsv（package_file / member / size / sha256）
#   优先 node1 上 tar -tzf 真实成员；失败降级为包级（member=*）并标 WARN；绝不阻塞部署。
gen_manifest() {
  local mt="$RUN_DIR/manifest.tsv"
  local mdir="${MANIFEST_DIR:-/root}"
  printf '# package_file\tmember\tsize\tsha256\n' > "$mt"
  if [ -z "${N1:-}" ]; then
    echo "[K] ⚠️ 无 node1 地址，manifest 为空（WARN，不阻塞）"
    return 0
  fi
  local tmp="$RUN_DIR/_manifest_members.tsv"
  python "$SCRIPT_DIR/rrun.py" exec "$N1" --no-rc --no-stderr \
    --cmd "cd ${mdir} 2>/dev/null || exit 0; for f in *.tar.gz *.tgz; do [ -f \"\$f\" ] || continue; sz=\$(stat -c %s \"\$f\" 2>/dev/null); sum=\$(sha256sum \"\$f\" 2>/dev/null | cut -d' ' -f1); tar -tzf \"\$f\" 2>/dev/null | while IFS= read -r m; do printf '%s\t%s\t%s\t%s\n' \"\$f\" \"\$m\" \"\$sz\" \"\$sum\"; done; done" \
    > "$tmp" 2>/dev/null
  if [ -s "$tmp" ] && grep -q "$(printf '\t')" "$tmp"; then
    cat "$tmp" >> "$mt"
    echo "[K] manifest（成员级）→ $mt（$(tail -n +2 "$mt" | wc -l | tr -d ' ') 行）"
  else
    echo "[K] ⚠️ 成员级 manifest 失败，降级为包级（member=*，WARN）"
    python "$SCRIPT_DIR/rrun.py" exec "$N1" --no-rc --no-stderr \
      --cmd "cd ${mdir} 2>/dev/null || exit 0; for f in *.tar.gz *.tgz; do [ -f \"\$f\" ] || continue; printf '%s\t*\t%s\t%s\n' \"\$f\" \"\$(stat -c %s \"\$f\" 2>/dev/null)\" \"\$(sha256sum \"\$f\" 2>/dev/null | cut -d' ' -f1)\"; done" \
      >> "$mt" 2>/dev/null
    if [ "$(tail -n +2 "$mt" | wc -l | tr -d ' ')" = "0" ]; then
      echo "[K] ⚠️ manifest 为空（chain.py 侧会标 manifest_missing，不阻塞）"
    fi
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 0
}

# K1-K5 收进函数：D1 段内门不通过时不执行，但不改部署退出码语义（不用 exit 1）
k_chain() {
  local PY=${PYTHON:-python}
  local PROBE_SKILL="/c/Users/majq1/.agents/skills/xinchuang-pkg-probe/scripts"
  local PROV_PY="$PROBE_SKILL/package_provenance.py"
  local REC_PY="$SCRIPT_DIR/deploy_record.py"
  local PROBE_RC=0

  # D9：manifest 先生成（A1），失败降级不阻塞
  gen_manifest

  if [ -n "${PROBE_SCANNER:-}" ] && [ -n "${PROBE_NODES:-}" ]; then
    if ! command -v python3 >/dev/null 2>&1; then
      echo "[K] ⚠️ 跳过版本探测：run.sh 依赖 python3（当前环境未找到）" | tee "$RUN_DIR/probe.log"
    elif [ ! -f "$PROBE_SKILL/run.sh" ]; then
      echo "[K] ⚠️ 跳过版本探测：缺 $PROBE_SKILL/run.sh" | tee "$RUN_DIR/probe.log"
    else
      echo "[K] 版本探测: scanner=$PROBE_SCANNER nodes=$PROBE_NODES"
      # run.sh 暂不支持 --run-id/--no-update；用 --dry-run 保证不写矩阵，产物落 RUN_DIR/probe
      bash "$PROBE_SKILL/run.sh" \
        --scanner "${PROBE_SCANNER}" \
        --nodes "${PROBE_NODES}" \
        --scanner-key "${PROBE_SCANNER_KEY:-$HOME/.ssh/id_rsa}" \
        --node-key "${PROBE_NODE_KEY:-/root/.ssh/id_rsa}" \
        --batch "$RUN_ID" \
        --result-dir "$RUN_DIR/probe" \
        --dry-run > "$RUN_DIR/probe.log" 2>&1
      PROBE_RC=$?
      if [ "$PROBE_RC" -ne 0 ]; then
        echo "[K] ⚠️ 版本探测失败 rc=$PROBE_RC（只记录，不判部署失败）→ $RUN_DIR/probe.log"
      fi
      # run.sh 自建 RUN_ID 子目录：取最新一个，把 3 个产物显式复制进 RUN_DIR
      LATEST=$(ls -1dt "$RUN_DIR/probe"/*/ 2>/dev/null | head -1)
      if [ -n "${LATEST:-}" ]; then
        for f in parsed.json result.json probe_raw.txt; do
          if [ -f "$LATEST$f" ]; then
            cp -f "$LATEST$f" "$RUN_DIR/$f" 2>/dev/null || true
          fi
        done
        echo "[K] probe 产物已复制: $(ls -1 "$RUN_DIR" 2>/dev/null | tr '\n' ' ')"
      fi
    fi
  else
    echo "[K] 未设置 PROBE_SCANNER/PROBE_NODES，跳过版本探测（写入 deploy_record 待确认）"
  fi

  # 包归属推导（只读，dry-run；本脚本不写表，--apply 语义已删除）
  if [ -f "$PROV_PY" ]; then
    "$PY" -I "$PROV_PY" --dry-run \
      --repo "${ONEINSTALL_REPO:-D:/git/oneinstall_v2}" \
      --manifest-members "$RUN_DIR/manifest.tsv" \
      --out "$RUN_DIR/provenance.json" \
      >> "$RUN_DIR/provenance.log" 2>&1 \
      && echo "[K] 包归属推导 OK → $RUN_DIR/provenance.json" \
      || echo "[K] ⚠️ 包归属推导失败（只记录）→ $RUN_DIR/provenance.log"
  else
    echo "[K] ⚠️ 缺 $PROV_PY，跳过包归属"
  fi

  # 部署记录（总是生成本地 md；RECORD_DOC=1 且双钥匙满足才发布）
  if [ -f "$REC_PY" ]; then
    REC_ARGS=(--run-id "$RUN_ID" --workdir "$WORKDIR" --run-dir "$RUN_DIR"
              --out "$RUN_DIR/deploy_record.md")
    if [ "${RECORD_DOC:-0}" = "1" ]; then
      REC_ARGS+=(--publish)
      [ -n "${APPROVE_DEPLOY_DOC:-}" ] && REC_ARGS+=(--approve-publish "$APPROVE_DEPLOY_DOC")
      [ -n "${RECORD_FOLDER:-}" ] && REC_ARGS+=(--folder "$RECORD_FOLDER")
    fi
    "$PY" -I "$REC_PY" "${REC_ARGS[@]}" >> "$RUN_DIR/deploy_record.log" 2>&1 \
      && echo "[K] 部署记录 OK → $RUN_DIR/deploy_record.md" \
      || echo "[K] ⚠️ 部署记录生成失败（不影响部署结论）→ $RUN_DIR/deploy_record.log"
  else
    echo "[K] ⚠️ 缺 $REC_PY，跳过部署记录"
  fi

  echo "[K] 闭环结束（probe rc=$PROBE_RC；部署结论不变）"
}

# D1 段内验收门：ACCLINE 不含 FAIL=0（空 / “未执行” / FAIL>0）→ 不跑 K1-K5。
# 只跳过闭环，不改部署退出码（设计 A0 是“钩子退出”，不是“部署失败”）。
if printf '%s' "${ACCLINE:-}" | grep -q 'FAIL=0'; then
  k_chain
else
  echo "[K] 验收 FAIL>0 或缺失，跳过 K1-K5（ACCLINE=${ACCLINE:-空}）"
  printf 'skip: ACCLINE=%s\n' "${ACCLINE:-空}" > "$RUN_DIR/k_skipped.txt" 2>/dev/null || true
fi

DEPLOY_OK=1
true
