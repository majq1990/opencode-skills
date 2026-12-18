# -*- coding: utf-8 -*-
"""阶段 verify：验收结果解析 + 服务 env 断言 + 运行态核对 + 生成验证截图。"""
import os
import re
import time

import ivp_common as C

OI = "/egova/onekey_install/oneinstall_v2"
META = OI + "/ansible/inventory/metadata.yml"


def _node_by_priv(nodes, priv):
    for n in nodes:
        if n["private_ip"] == priv:
            return n
    return None


def _meta_info(c, svc):
    cmd = r"""
export PATH=%(OI)s/src/bin:$PATH
M=%(META)s
echo "IP=$(yq '.microservice.%(svc)s.%(svc)s_1.ip // ""' $M 2>/dev/null)"
echo "PORT=$(yq '.microservice.%(svc)s.%(svc)s_1.server_port // ""' $M 2>/dev/null)"
echo "BASE=$(yq '.microservice.%(svc)s.%(svc)s_1.base_path // ""' $M 2>/dev/null)"
echo "LOGIN=$(yq '.microservice.%(svc)s.%(svc)s_1.login_url // ""' $M 2>/dev/null)"
echo "NAME=$(yq '.microservice.%(svc)s.%(svc)s_1.name // ""' $M 2>/dev/null)"
""" % {"OI": OI, "META": META, "svc": svc}
    out, _ = C.srun(c, cmd, timeout=60)
    info = {}
    for line in out.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            info[k.strip()] = v.strip().strip('"')
    return info


def _check_file(c, path, must_not_contain, must_match, label):
    out, _ = C.srun(c, "cat '%s' 2>/dev/null" % path, timeout=60)
    res = {"label": label, "file": path, "exists": bool(out.strip()), "items": [], "pass": True}
    for s in must_not_contain or []:
        cnt = out.count(s)
        ok = cnt == 0
        res["items"].append({"type": "not_contain", "pattern": s, "count": cnt, "ok": ok})
        res["pass"] = res["pass"] and ok
    for pat in must_match or []:
        m = re.search(pat, out)
        val = m.group(0) if m else ""
        ok = bool(m)
        res["items"].append({"type": "match", "pattern": pat, "value": val[:120], "ok": ok})
        res["pass"] = res["pass"] and ok
    # 关键行摘要
    keys = ["TD_URL", "TD_VERSION", "TD_USERNAME", "USERCENTER", "CAS_", "GIS_ENABLED"]
    lines = []
    for line in out.splitlines():
        if any(k in line for k in keys):
            lines.append(line.strip()[:160])
    res["key_lines"] = lines
    return res


def stage_verify(task, cfg, state):
    workdir = task["workdir"]
    facts = state["facts"]
    nodes = facts.get("nodes") or []
    if not nodes:
        raise RuntimeError("缺少 nodes")
    node1 = nodes[0]["public_ip"]
    chk = task.get("checks") or {}
    svc = chk.get("service") or "xuanzang"
    c1 = C.ssh(node1)
    try:
        info = _meta_info(c1, svc)
        C.log("metadata", svc, info)
        svc_ip = info.get("IP") or ""
        port = info.get("PORT") or ""
        base = info.get("BASE") or ""
        env_file = chk.get("env_file") or ((base.rstrip("/") + "/" + svc + ".env") if base else "/egova/apps/%s/%s.env" % (svc, svc))

        # 验收日志
        acc_cmd = (r"L=$(ls -t /egova/log/oneinstall/acceptance_2026*.log 2>/dev/null | head -1); echo L=$L; "
                   r"grep -aE '结果: PASS=' $L 2>/dev/null | tail -1; cat $L 2>/dev/null")
        out, _ = C.srun(c1, acc_cmd, timeout=60)
        acc_lines = out.splitlines()
        m = re.search(r"结果:\s*PASS=(\d+)\s+WARN=(\d+)\s+FAIL=(\d+)", out)
        acceptance = {"pass": 0, "warn": 0, "fail": 0, "lines": [], "raw_file": acc_lines[0][2:] if acc_lines and acc_lines[0].startswith("L=") else ""}
        if m:
            acceptance.update({"pass": int(m.group(1)), "warn": int(m.group(2)), "fail": int(m.group(3))})
        for g in chk.get("acceptance_grep") or []:
            hit = [ln.strip() for ln in acc_lines if g in ln]
            for h in hit[:3]:
                acceptance["lines"].append(h)
            if not hit:
                acceptance["lines"].append("（未找到验收行: %s）" % g)
        acceptance["ok"] = bool(m) and acceptance["fail"] == 0

        # 服务所在节点
        svc_node = _node_by_priv(nodes, svc_ip)
        if svc_node is None:
            # 从 login_url 推断
            lg = info.get("LOGIN") or ""
            mm = re.search(r"//([0-9.]+):", lg)
            if mm:
                svc_node = _node_by_priv(nodes, mm.group(1))
            if svc_node is None:
                svc_node = nodes[1] if len(nodes) > 1 else nodes[0]
            C.log("metadata IP 为空，按 login_url 推断 xuanzang 在 %s" % svc_node["name"])
        c_svc = C.ssh(svc_node["public_ip"])

        env_res = _check_file(c_svc, env_file, chk.get("env_must_not_contain"), chk.get("env_must_match"),
                              "%s 启动参数（%s）" % (svc, env_file))
        # 运行态
        out, _ = C.srun(c_svc, "systemctl is-active %s 2>/dev/null" % svc, timeout=30)
        active = out.strip()
        out, _ = C.srun(c_svc, "ss -lntp 2>/dev/null | grep ':%s '" % port, timeout=30)
        listen = out.strip()
        lg = info.get("LOGIN") or ""
        if "ip:port" in lg:
            lg = lg.replace("ip:port", "%s:8080" % nodes[0]["private_ip"])
        entry_code = ""
        if lg:
            out, _ = C.srun(c_svc, "curl -s -o /dev/null -w '%%{http_code}' -m 8 '%s' 2>/dev/null" % lg, timeout=30)
            entry_code = out.strip()
        runtime = {
            "node": svc_node["name"], "active": active, "port": port, "listen": listen,
            "entry_url": lg, "entry_http": entry_code,
            "ok": active == "active" and bool(listen) and entry_code in ("200", "301", "302"),
        }
        if not env_res["pass"] and (chk.get("env_expect_absent") or True):
            pass  # 交由上层判断

        extras = []
        for ck in chk.get("extra_checks") or []:
            hn = ck.get("host", "node1")
            n = None
            if hn.startswith("node"):
                try:
                    n = nodes[int(hn[4:]) - 1]
                except Exception:
                    n = None
            if n is None:
                n = nodes[0]
            cc = C.ssh(n["public_ip"])
            r = _check_file(cc, ck["file"], ck.get("must_not_contain"), ck.get("must_contain"),
                            ck.get("label") or ("%s 对照检查" % ck["file"]))
            r["node"] = n["name"]
            cc.close()
            extras.append(r)
        c_svc.close()
    finally:
        c1.close()

    all_pass = env_res["pass"] and runtime["ok"] and acceptance["ok"] and all(e["pass"] for e in extras)
    ver = {"done": True, "all_pass": all_pass, "service": svc, "metadata": info, "env": env_res,
           "runtime": runtime, "acceptance": acceptance, "extras": extras}
    ver["screenshots"] = make_screenshots(task, state, ver)
    return {"done": True, "facts": ver}


# ---------------- 截图 ----------------

def _render_png(title, body, out_path):
    try:
        from PIL import Image, ImageDraw, ImageFont
    except Exception:
        C.log("PIL 不可用，跳过截图:", out_path)
        return False
    font_path = r"C:\Windows\Fonts\msyh.ttc"
    fontb_path = r"C:\Windows\Fonts\msyhbd.ttc"
    title_font = ImageFont.truetype(fontb_path, 22)
    body_font = ImageFont.truetype(font_path, 18)
    width = 1240
    line_h = 29
    lines = body.splitlines()
    pad = 24
    header_h = 54
    h = header_h + pad + len(lines) * line_h + pad
    img = Image.new("RGB", (width, h), (30, 30, 30))
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, width, header_h], fill=(45, 45, 48))
    d.text((18, 12), title, font=title_font, fill=(235, 235, 235))
    y = header_h + pad
    for ln in lines:
        color = (220, 220, 220)
        if ln.strip().startswith("$"):
            color = (130, 200, 255)
        elif "[PASS]" in ln or "OK" in ln or "active" in ln or "修复后" in ln:
            color = (130, 225, 140)
        elif "FAIL" in ln or "❌" in ln:
            color = (255, 120, 120)
        elif "修复前" in ln or "【" in ln:
            color = (255, 200, 110)
        d.text((pad, y), ln, font=body_font, fill=color)
        y += line_h
    img.save(out_path)
    return True


def make_screenshots(task, state, ver):
    facts = state["facts"]
    wd = task["workdir"]
    ev = os.path.join(wd, "evidence")
    os.makedirs(ev, exist_ok=True)
    issue = task.get("issue")
    svc = ver["service"]
    jen = facts.get("jenkins") or {}
    chk = task.get("checks") or {}

    # 1) env 检查截图
    b = []
    before = chk.get("before_lines") or []
    if before:
        b.append("【修复前（案件原配置）】")
        b += ["  " + x for x in before]
        b.append("")
    b.append("【修复后实测（%s 生成 env，code 版本 %s）】" % (svc, jen.get("code_version") or "?"))
    b.append("$ cat " + ver["env"]["file"] + "  (node: %s)" % ver["runtime"]["node"])
    for it in ver["env"]["items"]:
        if it["type"] == "not_contain":
            b.append("grep -c %r  ->  %d   %s" % (it["pattern"], it["count"], "[OK]" if it["ok"] else "[FAIL]"))
        else:
            b.append("match /%s/  ->  %s   %s" % (it["pattern"], it["value"], "[OK]" if it["ok"] else "[FAIL]"))
    if ver["env"].get("key_lines"):
        b.append("")
        b.append("关键行：")
        b += ["  " + x for x in ver["env"]["key_lines"]]
    for ex in ver.get("extras") or []:
        b.append("")
        b.append("【对照 %s (%s)】" % (ex.get("label", ""), ex["node"]))
        for it in ex["items"]:
            b.append("  %s -> %s %s" % (it["pattern"], it.get("count", it.get("value", "")), "[OK]" if it["ok"] else "[FAIL]"))
        if ex.get("key_lines"):
            b += ["  " + x for x in ex["key_lines"][:4]]
    p1 = os.path.join(ev, "%s_verify_%s_env.png" % (issue, svc))
    ok1 = _render_png("%s %s 启动参数验证 · %s.env（修复前 vs 修复后）" % (issue, task.get("title", ""), svc), "\n".join(b), p1)

    # 2) 验收 + 运行态截图
    b2 = []
    b2.append("dev 测试包验证（dl_v2_dev.sh 下载 code_test 包）")
    b2.append("提交：")
    if jen.get("checkout_revision"):
        b2.append("  main %s" % jen["checkout_revision"][:12])
    if jen.get("build"):
        b2.append("  Jenkins oneinstall_v2_test #%s %s（RELEASE 未勾选，未发正式包）" % (jen["build"], jen.get("result")))
    if jen.get("code_version"):
        b2.append("  测试包 VERSION=%s（code_test 通道）" % jen["code_version"])
    b2.append("")
    acc = ver["acceptance"]
    b2.append("验收结果：PASS=%d WARN=%d FAIL=%d" % (acc.get("pass", 0), acc.get("warn", 0), acc.get("fail", 0)))
    b2 += ["  " + x for x in acc.get("lines", [])]
    b2.append("")
    rt = ver["runtime"]
    b2.append("运行态（%s）：" % rt["node"])
    b2.append("  $ systemctl is-active %s  ->  %s" % (svc, rt["active"]))
    b2.append("  $ ss -lntp | grep ':%s '  ->  %s" % (rt["port"], "LISTEN" if rt["listen"] else "NOT_LISTEN"))
    b2.append("  $ curl %s  ->  HTTP %s" % (rt.get("entry_url"), rt.get("entry_http")))
    p2 = os.path.join(ev, "%s_verify_acceptance.png" % issue)
    ok2 = _render_png("%s 一键 dev 包部署验收 · PASS=%d WARN=%d FAIL=%d" % (issue, acc.get("pass", 0), acc.get("warn", 0), acc.get("fail", 0)), "\n".join(b2), p2)

    paths = []
    if ok1:
        paths.append({"path": p1, "filename": os.path.basename(p1)})
    if ok2:
        paths.append({"path": p2, "filename": os.path.basename(p2)})
    return paths
