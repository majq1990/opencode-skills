#!/bin/bash
# render_check.sh —— 渲染结果回读校验（输出严格单行 KEY=VALUE，便于本地解析）
export PATH=/egova/onekey_install/oneinstall_v2/src/bin:$PATH
OI=/egova/onekey_install/oneinstall_v2
H="$OI/ansible/inventory/hosts.yml"
A="$OI/ansible/group_vars/all.yml"

h=$(yq '.all.hosts | [.node1.ansible_ssh_host, .node2.ansible_ssh_host, .node3.ansible_ssh_host] | join(",")' "$H" 2>/dev/null | tr -d '\r')
lic=$(yq '.egova_license_url' "$A" 2>/dev/null | tr -d '\r')
m1=$(yq '.ip_web_eurbanpro.hosts.master' "$OI/ansible/inventory/eurbanpro_multi_server.yml" 2>/dev/null | tr -d '\r')
echo "HOSTS=$h"
echo "LICENSE=$lic"
echo "MASTER_SAMPLE=$m1"
