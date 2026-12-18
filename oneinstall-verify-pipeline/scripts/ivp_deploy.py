# -*- coding: utf-8 -*-
"""阶段 init / deploy：初始化一键部署目录、渲染配置、step0/1/2、基础软件预装、step3 部署并监控。"""
import os
import time

import ivp_common as C

OI = "/egova/onekey_install/oneinstall_v2"


def render_script(priv_ips, license_url, outlet_ip):
    P1, P2, P3 = priv_ips[0], priv_ips[1], priv_ips[2]
    mappings = [
        ("ip_db_biz", "node1"), ("ip_db_stat", "node1"), ("ip_web_redis", "node1"), ("ip_web_nacos", "node1"),
        ("ip_tool_postgis", "node1"), ("ip_db_tdengine", "node1"), ("ip_web_media", "node1"), ("ip_web_job", "node1"),
        ("ip_nginx_main", "node1"),
        ("ip_web_gis", "node2"), ("ip_web_linglong", "node2"), ("ip_web_xuanzang", "node2"), ("ip_web_evaluation", "node2"),
        ("ip_web_materials", "node2"), ("ip_web_gisserver", "node2"), ("ip_db_tdengine_3", "node2"),
        ("ip_web_eurbanpro_sms", "node2"), ("ip_web_eurbanpro_patrol_gather", "node2"), ("ip_web_eurbanpro_trajectory", "node2"),
        ("ip_web_eurbanpro", "node3"), ("ip_web_usercenter", "node3"), ("ip_web_dataflow", "node3"),
        ("ip_web_dataflow_zookeeper", "node3"), ("ip_web_dex", "node3"), ("ip_web_other", "node3"),
        ("ip_web_kafka", "node3"), ("ip_web_usercenter_redis", "node3"), ("ip_web_eurbanpro_media", "node3"),
        ("ip_web_export", "node3"), ("ip_web_uma", "node3"),
    ]
    loops = "\n".join('  %s:%s \\' % m for m in mappings)
    return """#!/usr/bin/env bash
# oneinstall-verify-pipeline 自动生成：渲染 hosts.yml / eurbanpro_multi_server.yml / all.yml
set -e
export PATH=%(OI)s/src/bin:/usr/local/bin:$PATH
OI=%(OI)s
INV=$OI/ansible/inventory
ALL=$OI/ansible/group_vars/all.yml
P1=%(P1)s
P2=%(P2)s
P3=%(P3)s
LICENSE=%(LICENSE)s

yq -i '.all.hosts.node1.ansible_ssh_host = "'"$P1"'"' $INV/hosts.yml
yq -i '.all.hosts.node2.ansible_ssh_host = "'"$P2"'"' $INV/hosts.yml
yq -i '.all.hosts.node3.ansible_ssh_host = "'"$P3"'"' $INV/hosts.yml
yq -i '.all.hosts.node1.ansible_ssh_port = "22"' $INV/hosts.yml
yq -i '.all.hosts.node2.ansible_ssh_port = "22"' $INV/hosts.yml
yq -i '.all.hosts.node3.ansible_ssh_port = "22"' $INV/hosts.yml

for pair in \\
%(LOOPS)s ; do
  key=${pair%%:*}; host=${pair#*:}
  yq -i '.'"$key"'.hosts.master = "'"$host"'"' $INV/eurbanpro_multi_server.yml
done

yq -i '.ip_web_eurbanpro.hosts.slave = ["node2"]' $INV/eurbanpro_multi_server.yml
yq -i '.ip_web_usercenter.hosts.slave = ["node2"]' $INV/eurbanpro_multi_server.yml
yq -i '.ip_web_dex.hosts.slave = ["node2"]' $INV/eurbanpro_multi_server.yml

yq -i '.egova_license_url = "'"$LICENSE"'"' $ALL
yq -i '.outlet_nginx_ip = "%(OUTLET_IP)s"' $ALL
yq -i 'del(.ip_nginx_main.external_flag)' $INV/eurbanpro_multi_server.yml 2>/dev/null || true
echo RENDER_OK
""" % {"OI": OI, "P1": P1, "P2": P2, "P3": P3, "LICENSE": license_url, "LOOPS": loops, "OUTLET_IP": outlet_ip}


def run_step(c, step, content, timeout, workdir):
    d = os.path.join(workdir, "deploy")
    os.makedirs(d, exist_ok=True)
    C.put_text(c, "/root/step%s.txt" % step, content)
    cmd = ("cd %s && export PATH=$PWD/src/bin:/usr/local/bin:$PATH && "
           "cat /root/step%s.txt | timeout %d bash install.sh > /root/step%s.log 2>&1; echo RC=$?" % (OI, step, timeout, step))
    t0 = time.time()
    out, err = C.srun(c, cmd, timeout=timeout + 180)
    rc_line = [l for l in out.strip().splitlines() if l.startswith("RC=")]
    rc = rc_line[-1] if rc_line else out.strip()[-40:]
    C.log("step%s %s elapsed=%ds" % (step, rc, int(time.time() - t0)))
    try:
        s = c.open_sftp()
        s.get("/root/step%s.log" % step, os.path.join(d, "step%s.log" % step))
        s.close()
    except Exception:
        pass
    return rc


def init_and_render(node1_pub, task, cfg, state, workdir):
    nodes = state["facts"]["nodes"]
    c = C.ssh(node1_pub)
    out, _ = C.srun(c, "cd /root && head -n -1 oneinstall_v2.sh > oneinstall_v2_init.sh && chmod +x oneinstall_v2_init.sh && echo OK", timeout=30)
    C.log("init copy:", out.strip())
    t0 = time.time()
    out, _ = C.srun(c, "cd /root && timeout 2400 bash oneinstall_v2_init.sh < /dev/null > /root/init.log 2>&1; echo RC=$?; tail -2 /root/init.log; ls -d %s/install.sh && echo INIT_OK" % OI, timeout=2500)
    if "INIT_OK" not in out:
        c.close()
        raise RuntimeError("一键部署初始化失败: %s" % out[-400:])
    C.log("init OK elapsed=%ds" % int(time.time() - t0))

    lic = task.get("license_url") or cfg.get("license_url")
    rs = render_script([n["private_ip"] for n in nodes[:3]], lic, nodes[0]["private_ip"])
    rp = os.path.join(workdir, "render.sh")
    with open(rp, "w", encoding="utf-8", newline="\n") as f:
        f.write(rs)
    C.put_file(c, rp, "/root/render.sh")
    out, _ = C.srun(c, "bash /root/render.sh 2>&1 | tail -3", timeout=120)
    C.log("render:", out.strip()[-120:])
    if "RENDER_OK" not in out:
        c.close()
        raise RuntimeError("render 失败: %s" % out[-300:])
    out, _ = C.srun(c, "export PATH=%s/src/bin:/usr/local/bin:$PATH; cat %s/.VERSION 2>/dev/null; yq '.all.hosts | length' %s/ansible/inventory/hosts.yml" % (OI, OI, OI), timeout=60)
    c.close()
    C.log("installed code .VERSION / hosts count:", out.strip().replace("\n", " / "))
    return {"done": True}


def _software_stage(c, task, cfg):
    sw = (task.get("deploy") or {}).get("software") or ((cfg.get("defaults") or {}).get("software")) or [
        "mysql:node1", "redis:node1", "redis:node3", "nacos:node1", "TDengine:node1",
        "TDengine3:node2", "zookeeper:node3", "kafka:node3", "postgresql:node1"]
    for item in sw:
        T, H = item.split(":")
        log = "/root/sw_%s_%s.log" % (T, H)
        cmd = ("export PATH=%s/src/bin:$PATH; cd %s/shell/tools && "
               "echo y | timeout 2400 bash i_software.sh %s %s > %s 2>&1; echo RC=$?" % (OI, OI, T, H, log))
        t0 = time.time()
        out, _ = C.srun(c, cmd, timeout=2600)
        chk, _ = C.srun(c, "grep -cE 'failed=1|安装失败' %s 2>/dev/null | head -1" % log, timeout=60)
        bad = chk.strip()
        C.log("SW %s@%s %s bad=%s elapsed=%ds" % (T, H, out.strip()[-6:], bad, int(time.time() - t0)))
        if bad not in ("0", ""):
            detail, _ = C.srun(c, "grep -aE 'failed=1|安装失败|FAILED' %s | head -3; tail -5 %s" % (log, log), timeout=60)
            raise RuntimeError("基础软件安装失败 %s@%s: %s" % (T, H, detail[:400]))


def _monitor_deploy(c, workdir, max_minutes=240):
    d = os.path.join(workdir, "deploy")
    os.makedirs(d, exist_ok=True)
    q = r"""
L=/egova/log/oneinstall/deploy.latest.log
alive=$(ps -ef | grep -E 'i_common_software.sh|run_deploy_bg.sh' | grep -v grep | wc -l)
failed=$(grep -aE 'failed=[1-9]' $L 2>/dev/null | wc -l)
ok=$(grep -ac '安装成功' $L 2>/dev/null)
fail=$(grep -ac '安装失败' $L 2>/dev/null)
last=$(grep -aE '开始安装|安装成功|安装失败|PLAY RECAP' $L 2>/dev/null | tail -1 | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\r' | cut -c1-100)
echo "alive=$alive failed_recap=$failed ok=$ok fail=$fail last=$last"
"""
    time.sleep(20)
    last = ""
    zero_streak = 0
    t0 = time.time()
    while time.time() - t0 < max_minutes * 60:
        try:
            out, _ = C.srun(c, q, timeout=60)
            line = out.strip().replace("\n", " ")
            if line != last:
                C.log("deploy:", line)
                last = line
            if "alive=0" in line:
                zero_streak += 1
                if zero_streak >= 2:
                    C.log("deploy ended")
                    break
            else:
                zero_streak = 0
        except Exception as e:
            C.log("deploy poll err:", str(e)[:120])
        time.sleep(60)
    else:
        raise RuntimeError("等待应用部署超时 (%s 分钟)" % max_minutes)
    try:
        cap, _ = C.srun(c, "tail -80 /egova/log/oneinstall/deploy.latest.log | sed 's/\\x1b\\[[0-9;]*m//g'", timeout=60)
        with open(os.path.join(d, "deploy_tail.txt"), "w", encoding="utf-8") as f:
            f.write(cap)
    except Exception:
        pass
    return {"monitor_last": last}


def stage_init(task, cfg, state):
    workdir = task["workdir"]
    nodes = state["facts"].get("nodes") or []
    if not nodes:
        raise RuntimeError("缺少 nodes")
    init_and_render(nodes[0]["public_ip"], task, cfg, state, workdir)
    return {"done": True}


def stage_deploy(task, cfg, state):
    workdir = task["workdir"]
    nodes = state["facts"].get("nodes") or []
    if not nodes:
        raise RuntimeError("缺少 nodes")
    node1 = nodes[0]["public_ip"]
    c = C.ssh(node1)
    try:
        rc0 = run_step(c, "0", "0\n7777\n", 1800, workdir)
        if "RC=0" not in rc0:
            raise RuntimeError("step0 失败: %s" % rc0)
        rc1 = run_step(c, "1", "1\n", 2400, workdir)
        if "RC=0" not in rc1:
            raise RuntimeError("step1 失败: %s" % rc1)
        step2 = "".join("2\n0\n%s\n" % n["private_ip"] for n in nodes[1:]) + "q\n"
        rc2 = run_step(c, "2", step2, 900, workdir)
        if "RC=0" not in rc2:
            raise RuntimeError("step2 失败: %s" % rc2)

        _software_stage(c, task, cfg)

        yes = int((task.get("deploy") or {}).get("step3_yes", ((cfg.get("defaults") or {}).get("step3_yes", 40))))
        step3 = "3\n2\n1\n" + "\n".join(["y"] * yes) + "\n"
        run_step(c, "3", step3, 1200, workdir)
        res = _monitor_deploy(c, workdir, int((task.get("deploy") or {}).get("max_minutes", 240)))
    finally:
        c.close()
    return {"done": True, "facts": res}
