#!/usr/bin/env bash
# prep3.sh — 三节点准备：公钥分发 / systemd 目录 / 互信 / yq
set -uo pipefail
N1=${1:?}; N2=${2:?}; N3=${3:?}; P2=${4:?}; P3=${5:?}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKDIR=/d/opencode/file/$(date +%F); mkdir -p "$WORKDIR"
exec > >(tee -a "$WORKDIR/prep3.log") 2>&1
echo "==== 三节点准备 $(date '+%F %T') ===="
R() { python "$SCRIPT_DIR/rrun.py" exec "$@"; }

PUB=$(cat ~/.ssh/id_rsa.pub)
for ip in "$N1" "$N2" "$N3"; do
  R "$ip" --cmd "mkdir -p ~/.ssh /etc/systemd/system.conf.d && chmod 700 ~/.ssh; grep -qF '${PUB:20:40}' ~/.ssh/authorized_keys 2>/dev/null || echo '$PUB' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; echo OK_$ip" | grep -q OK_ || { echo "FAIL 公钥 $ip"; exit 1; }
  echo "  公钥+systemd目录 OK $ip"
done

# node1 自身密钥（用于 node1→node2/3 互信）
R "$N1" --cmd "[ -f ~/.ssh/id_rsa ] || ssh-keygen -t rsa -N '' -f ~/.ssh/id_rsa >/dev/null 2>&1; cat ~/.ssh/id_rsa.pub" 2>/dev/null | grep ssh-rsa > "$WORKDIR/n1pub.txt"
N1PUB=$(head -1 "$WORKDIR/n1pub.txt")
[ -n "$N1PUB" ] || { echo "FAIL 取 node1 公钥"; exit 1; }
for ip in "$N1" "$N2" "$N3"; do
  R "$ip" --cmd "grep -qF '${N1PUB:20:40}' ~/.ssh/authorized_keys 2>/dev/null || echo '$N1PUB' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; echo KEY_OK" | grep -q KEY_OK || { echo "FAIL node1 公钥入 $ip"; exit 1; }
done
echo "  node1 公钥三台落地 OK"

R "$N1" --cmd "ssh-keyscan -T 5 $N2 $N3 2>/dev/null >> ~/.ssh/known_hosts; ssh -o StrictHostKeyChecking=no -o ConnectTimeout=8 root@$P2 hostname && ssh -o StrictHostKeyChecking=no -o ConnectTimeout=8 root@$P3 hostname && echo MESH_OK" | grep -q MESH_OK || { echo "FAIL node1→node2/3 互信"; exit 1; }
echo "  互信 OK"

# yq 检查（install.sh 硬依赖）
YC=$(R "$N1" --cmd "OI=/egova/onekey_install/oneinstall_v2; export PATH=\$OI/src/bin:\$PATH; which yq >/dev/null 2>&1 && yq --version | head -1 || echo NO_YQ" 2>/dev/null | tail -1)
echo "  yq: $YC"
case "$YC" in
  NO_YQ*) R "$N1" --cmd "curl -sL -m 120 -o /usr/local/bin/yq https://github.com/mikefarah/yq/releases/download/v4.44.3/yq_linux_amd64 && chmod 755 /usr/local/bin/yq && /usr/local/bin/yq --version | head -1" 2>/dev/null | tail -1 | sed 's/^/  安装后: /' ;;
esac
echo "==== 准备完成 ===="
