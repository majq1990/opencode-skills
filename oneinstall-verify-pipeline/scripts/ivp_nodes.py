# -*- coding: utf-8 -*-
"""阶段 dl：节点初始化（hostname/SSH 互信/dl_v2_dev.sh）+ dev 通道下载（code_test）。"""
import os
import time

import ivp_common as C


def _wait_ssh(nodes, password, tries=30):
    for n in nodes:
        ok = False
        for i in range(tries):
            try:
                c = C.ssh(n["public_ip"], password=password, timeout=12)
                C.srun(c, "echo OK", timeout=15)
                c.close()
                ok = True
                break
            except Exception:
                time.sleep(6)
        if not ok:
            raise RuntimeError("SSH 连不上 %s (%s)" % (n["public_ip"], n["name"]))


def setup_nodes(nodes, cfg, password):
    _wait_ssh(nodes, password)
    pub_path = os.path.expanduser(r"~\.ssh\id_rsa.pub")
    if not os.path.isfile(pub_path):
        raise RuntimeError("缺少本机公钥 %s（请先生成 ~/.ssh/id_rsa）" % pub_path)
    pub = open(pub_path, "rb").read().decode().strip()
    for n in nodes:
        c = C.ssh(n["public_ip"], password=password)
        cmd = r"""
echo '%(host)s' > /etc/hostname
echo '%(host)s' > /proc/sys/kernel/hostname
sed -i '/127.0.0.1/d' /etc/hosts 2>/dev/null
echo '127.0.0.1   %(host)s localhost localhost.localdomain' >> /etc/hosts
mkdir -p ~/.ssh && chmod 700 ~/.ssh
grep -qF '%(mark)s' ~/.ssh/authorized_keys 2>/dev/null || echo '%(pub)s' >> ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
echo HOST=$(hostname)
""" % {"host": n["hostname"], "mark": pub[20:60], "pub": pub}
        out, _ = C.srun(c, cmd, timeout=60)
        c.close()
        C.log("setup", n["hostname"], out.strip().splitlines()[-1] if out.strip() else "")

    # node1 keypair + mesh
    c = C.ssh(nodes[0]["public_ip"], password=password)
    out, _ = C.srun(c, "cat ~/.ssh/id_rsa.pub 2>/dev/null || (ssh-keygen -t rsa -N '' -f ~/.ssh/id_rsa -q && cat ~/.ssh/id_rsa.pub)", timeout=30)
    n1pub = out.strip().splitlines()[-1]
    c.close()
    all_ips = [n["public_ip"] for n in nodes] + [n["private_ip"] for n in nodes]
    for n in nodes:
        c = C.ssh(n["public_ip"], password=password)
        cmd = "grep -qF '%s' ~/.ssh/authorized_keys 2>/dev/null || echo '%s' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys\n" % (n1pub[20:60], n1pub)
        cmd += "ssh-keyscan -T 5 %s 2>/dev/null >> ~/.ssh/known_hosts; sort -u ~/.ssh/known_hosts -o ~/.ssh/known_hosts 2>/dev/null || true\n" % " ".join(all_ips)
        C.srun(c, cmd, timeout=60)
        c.close()
    # mesh test
    c = C.ssh(nodes[0]["public_ip"])
    ips = [n["private_ip"] for n in nodes[1:]]
    out, _ = C.srun(c, "for ip in %s; do timeout 8 ssh -o StrictHostKeyChecking=no -o BatchMode=yes -o ConnectTimeout=6 root@$ip hostname; done" % " ".join(ips), timeout=90)
    C.log("mesh:", out.strip().replace("\n", " | ")[:160])
    # dl_v2_dev.sh
    ops = cfg["oneops"]
    out, _ = C.srun(c, "cd /root && curl -sL -m 90 -u '%s:%s' -o dl_v2_dev.sh %s/one/v2/dl_v2_dev.sh && wc -c dl_v2_dev.sh && head -1 dl_v2_dev.sh"
                    % (ops["user"], ops["password"], ops["host"].rstrip("/")), timeout=120)
    C.log("dl_v2_dev.sh:", out.strip().replace("\n", " | ")[:160])
    if "dl_v2_dev.sh" not in out:
        c.close()
        raise RuntimeError("下载 dl_v2_dev.sh 失败")
    c.close()


def build_dl_input(cfg, task):
    dl = dict(((cfg.get("defaults") or {}).get("dl") or {}))
    dl.update(task.get("dl") or {})
    lines = [str(x) for x in dl.get("os_menu", [3, 1, 1])]
    lines.append(str(dl.get("base_select", 2)))
    script_sel = int(dl.get("script_select", 2))
    lines.append(str(script_sel))
    if script_sel == 1:
        lines.append(str(dl.get("web_ver_select", 1)))
    lines.append("")
    lines.append(str(dl.get("account", "majianquan")))
    lines.append(str(dl.get("password", "Egova@1234")))
    lines += [str(x) for x in dl.get("post_inputs", ["0"])]
    return "\n".join(lines) + "\n"


def start_download(node1_pub, inp):
    c = C.ssh(node1_pub)
    C.put_text(c, "/root/dl_input.txt", inp)
    C.put_text(c, "/root/start_dl.sh",
               "#!/bin/bash\ncd /root\nsetsid nohup bash dl_v2_dev.sh < /root/dl_input.txt > /root/dl_v2_dev.log 2>&1 &\necho STARTED\n")
    out, _ = C.srun(c, "bash /root/start_dl.sh", timeout=30)
    C.log("download start:", out.strip()[:60])
    c.close()


def wait_download(node1_pub, min_packages=30, timeout_minutes=300):
    t0 = time.time()
    last = ""
    while time.time() - t0 < timeout_minutes * 60:
        try:
            c = C.ssh(node1_pub)
            out, _ = C.srun(c, r"""
running=$(ps -ef | grep 'bash dl_v2_dev.sh' | grep -v grep | wc -l)
cnt=$(ls /root/*.tar.gz 2>/dev/null | wc -l)
sz=$(du -sh /root 2>/dev/null | cut -f1)
fail=$(grep -ac '下载失败' /root/dl_v2_dev.log 2>/dev/null)
echo "running=$running cnt=$cnt size=$sz fail=$fail"
""", timeout=40)
            c.close()
            line = out.strip().replace("\n", " ")
            if line != last:
                C.log("dl:", line)
                last = line
            kv = dict(x.split("=", 1) for x in line.split() if "=" in x)
            if kv.get("fail", "0") not in ("0", ""):
                raise RuntimeError("dl_v2_dev 下载失败计数 > 0: %s（见 node1 /root/dl_v2_dev.log）" % line)
            if kv.get("running") == "0":
                cnt = int(kv.get("cnt", "0"))
                if cnt < min_packages:
                    raise RuntimeError("下载结束但包数量 %d < %d: %s" % (cnt, min_packages, line))
                return {"packages": cnt, "size": kv.get("size", "")}
        except RuntimeError:
            raise
        except Exception as e:
            C.log("dl poll err:", str(e)[:120])
        time.sleep(45)
    raise RuntimeError("等待 dl_v2_dev 下载超时 (%s 分钟)" % timeout_minutes)


def stage_dl(task, cfg, state):
    facts = state.setdefault("facts", {})
    nodes = facts.get("nodes") or []
    if not nodes:
        raise RuntimeError("缺少 nodes（先跑 ecs 阶段）")
    ecs_facts = facts.get("ecs") or {}
    password = ecs_facts.get("password") or cfg["ecs"]["password"]
    setup_nodes(nodes, cfg, password)
    inp = build_dl_input(cfg, task)
    start_download(nodes[0]["public_ip"], inp)
    dl = dict((cfg.get("defaults") or {}).get("dl") or {})
    dl.update(task.get("dl") or {})
    res = wait_download(nodes[0]["public_ip"], int(dl.get("min_packages", 30)), int(dl.get("timeout_minutes", 300)))
    return {"done": True, "facts": res}
