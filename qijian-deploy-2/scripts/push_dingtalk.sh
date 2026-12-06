#!/bin/bash
# 钉钉推送 helper
# 用法：push_dingtalk.sh "<标题>" "<正文>"
# 自动在正文首行加 #oneinstall 标签（钉钉机器人关键词过滤需要此 tag）
# 环境变量 DINGTALK_WEBHOOK_TOKEN 提供 token；或写入 ~/.qijian/dingtalk_webhook_token
# D15：不再内置 token；历史 token 必须立即在钉钉机器人后台重置
#
# 两个必须遵守的约束（2026-11-12 实测）：
#   ① JSON 必须纯 ASCII：中文一律 \uXXXX 转义。直接 -d "{\"...中文...\"}" 经 Windows shell
#      传参会按本地代码页编码，钉钉收到就是乱码（实测出现"遞🅿🅿🅿"）。
#   ② 必须去重：部署失败会重试，每轮都推会把群刷爆。同一内容 10 分钟内只推一次。
set -eu

TOKEN="${DINGTALK_WEBHOOK_TOKEN:-}"
if [ -z "$TOKEN" ] && [ -f "${DINGTALK_WEBHOOK_TOKEN_FILE:-$HOME/.qijian/dingtalk_webhook_token}" ]; then
  TOKEN=$(head -1 "${DINGTALK_WEBHOOK_TOKEN_FILE:-$HOME/.qijian/dingtalk_webhook_token}")
fi
[ -n "$TOKEN" ] || { echo "[FATAL] 未配置 DINGTALK_WEBHOOK_TOKEN 或 ~/.qijian/dingtalk_webhook_token" >&2; exit 2; }
URL="https://oapi.dingtalk.com/robot/send?access_token=${TOKEN}"
STATE_DIR="${TMPDIR:-/tmp}/qijian-dingtalk"
mkdir -p "$STATE_DIR"

title="${1:-麒舰部署事件}"
body="${2:-}"

# 纯 ASCII JSON，避免任何编码问题
python - "$title" "$body" > "$STATE_DIR/_payload.json" <<'PY'
import json, sys
title, body = sys.argv[1], sys.argv[2]
content = f"#oneinstall\n{title}\n{body}"
print(json.dumps({"msgtype": "text", "text": {"content": content}}, ensure_ascii=True))
PY

# 10 分钟去重
HASH=$(md5sum "$STATE_DIR/_payload.json" | cut -d' ' -f1)
LAST="$STATE_DIR/.last"
if [ -f "$LAST" ]; then
  PREV=$(cat "$LAST")
  PREV_TS="${PREV%%|*}"; PREV_HASH="${PREV#*|}"
  if [ "$PREV_HASH" = "$HASH" ] && [ $(( $(date +%s) - PREV_TS )) -lt 600 ]; then
    echo "[push_dingtalk] 跳过重复推送（10 分钟内同内容）"
    exit 0
  fi
fi
echo "$(date +%s)|$HASH" > "$LAST"

curl -s -m 15 -H 'Content-Type: application/json' -X POST "$URL" --data-binary @"$STATE_DIR/_payload.json"
echo
