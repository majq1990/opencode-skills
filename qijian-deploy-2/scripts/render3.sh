#!/usr/bin/env bash
# render3.sh — 三节点渲染（node1/node2/node3），按 2026-11-06 成功部署的分配
set -e
export PATH=/egova/onekey_install/oneinstall_v2/src/bin:$PATH
OI=/egova/onekey_install/oneinstall_v2
INV=$OI/ansible/inventory
ALL=$OI/ansible/group_vars/all.yml
P1="$1"; P2="$2"; P3="$3"
LICENSE='172.21.133.146:11113'

# hosts.yml：三节点 IP
yq -i ".all.hosts.node1.ansible_ssh_host = \"$P1\"" $INV/hosts.yml
yq -i ".all.hosts.node2.ansible_ssh_host = \"$P2\"" $INV/hosts.yml
yq -i ".all.hosts.node3.ansible_ssh_host = \"$P3\"" $INV/hosts.yml
yq -i ".all.hosts.node1.ansible_ssh_port = \"22\"" $INV/hosts.yml
yq -i ".all.hosts.node2.ansible_ssh_port = \"22\"" $INV/hosts.yml
yq -i ".all.hosts.node3.ansible_ssh_port = \"22\"" $INV/hosts.yml

# eurbanpro_multi_server.yml：master 填主机名
for pair in \
  "ip_db_biz:node1" "ip_db_stat:node1" "ip_web_redis:node1" "ip_web_nacos:node1" \
  "ip_tool_postgis:node1" "ip_db_tdengine:node1" "ip_web_media:node1" "ip_web_job:node1" \
  "ip_web_gis:node2" "ip_web_linglong:node2" "ip_web_xuanzang:node2" "ip_web_evaluation:node2" \
  "ip_web_materials:node2" "ip_web_gisserver:node2" "ip_db_tdengine_3:node2" \
  "ip_web_eurbanpro_sms:node2" "ip_web_eurbanpro_patrol_gather:node2" "ip_web_eurbanpro_trajectory:node2" \
  "ip_web_eurbanpro:node3" "ip_web_usercenter:node3" "ip_web_dataflow:node3" "ip_web_dataflow_zookeeper:node3" \
  "ip_web_dex:node3" "ip_web_other:node3" "ip_web_kafka:node3" "ip_web_usercenter_redis:node3" \
  "ip_web_eurbanpro_media:node3" "ip_web_export:node3" "ip_uma_placeholder:node3" ; do
  key=${pair%%:*}; host=${pair#*:}
  [ "$key" = "ip_uma_placeholder" ] && continue
  yq -i ".${key}.hosts.master = \"${host}\"" $INV/eurbanpro_multi_server.yml
done
yq -i '.ip_web_eurbanpro.hosts.slave = ["node2"]' $INV/eurbanpro_multi_server.yml
yq -i '.ip_web_usercenter.hosts.slave = ["node2"]' $INV/eurbanpro_multi_server.yml
yq -i '.ip_web_dex.hosts.slave = ["node2"]' $INV/eurbanpro_multi_server.yml
# UMA 不在麒舰栈
yq -i '.ip_web_uma.need_flag = 0' $INV/eurbanpro_multi_server.yml

# all.yml：出口 nginx + license
yq -i ".outlet_nginx_ip = \"$P1\"" $ALL
yq -i ".egova_license_url = \"$LICENSE\"" $ALL

# metadata.yml：service 段 null -> {}（outlet_nginx NoneType 坑）
yq -i '.service |= with_entries(.value = (.value // {}))' $INV/metadata.yml

echo "RENDER_OK"
echo "--- hosts.yml all.hosts ---"
yq '.all.hosts' $INV/hosts.yml
echo "--- license/outlet ---"
yq '.outlet_nginx_ip, .egova_license_url' $ALL
echo "--- metadata.service ---"
yq '.service' $INV/metadata.yml | head -20
