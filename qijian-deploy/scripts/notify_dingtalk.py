#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""钉钉 webhook 文本推送（UTF-8 安全）。

从 stdin 读取要发送的正文（原始字节），以 UTF-8 JSON POST 到 webhook。
背景：Windows/Git Bash 下 LANG=C 时，把中文放进 `curl -d "$json"` 的 argv 会被
curl 按系统 ANSI 代码页（GBK）转码，钉钉按 UTF-8 解码变成 `���` 乱码。
改为 stdin 传内容 + Python urllib 发送，彻底绕开 argv 转码。

用法：printf '%s' "$content" | python notify_dingtalk.py "<webhook_url>"
"""
import json
import sys
import urllib.request


def _decode(raw):
    for enc in ("utf-8", "gbk"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            pass
    return raw.decode("utf-8", "replace")


def main():
    if len(sys.argv) < 2:
        sys.stderr.write("usage: notify_dingtalk.py <webhook_url> < content\n")
        return 2
    url = sys.argv[1]
    content = _decode(sys.stdin.buffer.read())
    if not content.strip():
        sys.stderr.write("empty content\n")
        return 1
    payload = json.dumps(
        {"msgtype": "text", "text": {"content": content}}, ensure_ascii=False
    ).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=payload,
        headers={"Content-Type": "application/json; charset=utf-8"},
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            sys.stdout.write(resp.read().decode("utf-8", "replace") + "\n")
    except Exception as e:  # noqa: BLE001
        sys.stderr.write("notify failed: %s\n" % e)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
