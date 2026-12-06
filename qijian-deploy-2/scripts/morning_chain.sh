#!/usr/bin/env bash
# morning_chain.sh — 早班全自动链（计划任务调用，不依赖 agent 会话）：
# 采购 1 台 → 分配公网IP → 等 Running → 跑 dl_verify（下载→解压→菜单）→ 写 SUMMARY
# 幂等：当天 instances-morning.txt 存在且实例 Running 则直接复用 IP 跑 dl_verify，不重购。
set -uo pipefail
REGION=cn-wulanchabu; ZONE=cn-wulanchabu-c
IMAGE=m-0jl4fem5xgqm8roo9hhq
VSW=vsw-0jlfj7todyuefm058cws1
SG=sg-0jl01sye88jzlm50c89d
TYPE=ecs.e-c1m4.2xlarge
DISK=100
PROJECT=faq
# D15：root 口令不写死；环境变量优先，其次 ~/.qijian/root_pass
ROOT_PASS=${ROOT_PASS:-}
if [ -z "${ROOT_PASS:-}" ] && [ -f "${ROOT_PASS_FILE:-$HOME/.qijian/root_pass}" ]; then
  ROOT_PASS=$(head -1 "${ROOT_PASS_FILE:-$HOME/.qijian/root_pass}")
fi
[ -n "${ROOT_PASS:-}" ] || { echo "[FATAL] 未配置 ROOT_PASS 或 ~/.qijian/root_pass，拒绝采购"; exit 2; }
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DAY=$(date +%F); TAG=$(date +%m%d)
WORKDIR=/d/opencode/file/$DAY
LOG=$WORKDIR/morning.log
mkdir -p "$WORKDIR"; exec > >(tee -a "$LOG") 2>&1
echo "==== 早班链 $(date '+%F %T') ===="

have_running() { # $1=公网IP：sshd 通即复用
  python "$SCRIPT_DIR/rrun.py" exec "$1" --cmd 'echo alive' 2>/dev/null | grep -q alive
}
if [ -s "$WORKDIR/instances-morning.txt" ]; then
  N1=$(head -1 "$WORKDIR/instances-morning.txt" | cut -d' ' -f1)
  if [ -n "${N1:-}" ] && have_running "$N1"; then
    echo "[reuse] 复用今日机器 $N1"
  else
    echo "[reuse] 记录失效，重新采购"; rm -f "$WORKDIR/instances-morning.txt"; N1=""
  fi
fi
if [ ! -s "$WORKDIR/instances-morning.txt" ]; then
  echo "[buy] 采购 1 台..."
  ID=$(aliyun ecs RunInstances \
    --RegionId "$REGION" --ZoneId "$ZONE" --ImageId "$IMAGE" --InstanceType "$TYPE" \
    --VSwitchId "$VSW" --SecurityGroupId "$SG" \
    --SystemDisk.Category cloud_essd --SystemDisk.Size "$DISK" \
    --InternetMaxBandwidthOut 100 --InternetChargeType PayByTraffic \
    --InstanceChargeType PostPaid --SpotStrategy SpotAsPriceGo --SpotDuration 0 \
    --Password "$ROOT_PASS" --Amount 1 \
    --HostName qijian-morning --InstanceName "qijian-morning-$TAG" \
    | python -c 'import json,sys; print(json.load(sys.stdin)["InstanceIdSets"]["InstanceIdSet"][0])')
  [ -n "${ID:-}" ] || { echo "PURCHASE_FAIL"; exit 2; }
  echo "实例: $ID"; echo "$ID" > "$WORKDIR/instance-morning-id.txt"
  aliyun ecs AllocatePublicIpAddress --RegionId "$REGION" --InstanceId "$ID" >/dev/null 2>&1 || true
  for i in $(seq 1 40); do
    ST=$(aliyun ecs DescribeInstanceAttribute --RegionId "$REGION" --InstanceId "$ID" \
      | python -c 'import json,sys; print(json.load(sys.stdin)["Status"])' 2>/dev/null || echo Pending)
    [ "$ST" = "Running" ] && break; sleep 15
  done
  sleep 30
  N1=$(aliyun ecs DescribeInstanceAttribute --RegionId "$REGION" --InstanceId "$ID" \
    | python -c 'import json,sys; d=json.load(sys.stdin); print((d.get("PublicIpAddress",{}).get("IpAddress",["?"])[0]))')
  P1=$(aliyun ecs DescribeInstanceAttribute --RegionId "$REGION" --InstanceId "$ID" \
    | python -c 'import json,sys; print(json.load(sys.stdin)["VpcAttributes"]["PrivateIpAddress"]["IpAddress"][0])')
  echo "$N1 $P1" > "$WORKDIR/instances-morning.txt"
  echo "机器: 公网 $N1 私网 $P1"
fi
N1=$(head -1 "$WORKDIR/instances-morning.txt" | cut -d' ' -f1)
for i in $(seq 1 20); do have_running "$N1" && break; echo "等 sshd...($i)"; sleep 15; done
have_running "$N1" || { echo "SSH_FAIL $N1"; exit 3; }
bash "$SCRIPT_DIR/dl_verify.sh" "$N1" "$PROJECT"
RC=$?
echo "早班链结束 rc=$RC"
echo "$RC" > "$WORKDIR/morning.rc"
