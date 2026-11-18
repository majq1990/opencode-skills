#!/bin/bash
# 探测 dl_v2.sh 菜单（openEuler 场景）：只打印菜单，不真下载
cd /root || exit 1
[ -f dl_v2.sh ] || { echo "dl_v2.sh 不存在"; exit 1; }
printf '\n\n\n\n\n\n\n\n\n\n' | timeout 20 bash dl_v2.sh 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | head -40
