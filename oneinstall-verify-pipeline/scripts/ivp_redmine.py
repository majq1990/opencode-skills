# -*- coding: utf-8 -*-
"""阶段 report（Redmine 部分）：上传验证截图 → 评论（提交/打包/验证结论）→ 改状态+指派（批回测试）。"""
import io
import json
import os
import time
import urllib.parse

import ivp_common as C

BASE = "https://faq.egova.com.cn:7787"


def auto_notes(task, state):
    facts = state["facts"]
    jen = facts.get("jenkins") or {}
    ver = facts.get("verify") or {}
    issue = task.get("issue")
    lines = []
    lines.append("已按案件要求完成一键部署调整，dev 测试包验证通过，转测试更新包验证。")
    lines.append("")
    lines.append("一、修改内容（提交信息）")
    for x in (task.get("redmine") or {}).get("commit_lines") or []:
        lines.append("- " + x)
    lines.append("- 已合入 main：%s" % (jen.get("checkout_revision") or "?"))
    for x in (task.get("redmine") or {}).get("change_lines") or []:
        lines.append("  " + x)
    lines.append("")
    lines.append("二、打包")
    lines.append("- Jenkins %s #%s %s（checkout %s，RELEASE 未勾选，未发正式包）" % (
        "oneinstall_v2_test", jen.get("build"), jen.get("result"), (jen.get("checkout_revision") or "")[:10]))
    lines.append("- 测试包版本 VERSION=%s（code_test 通道）" % (jen.get("code_version") or "?"))
    lines.append("")
    lines.append("三、服务器验证（dev 通道 dl_v2_dev.sh，%s 节点）" % len(facts.get("nodes") or []))
    acc = ver.get("acceptance") or {}
    lines.append("- 一键部署验收：PASS=%s WARN=%s FAIL=%s（%s）" % (
        acc.get("pass"), acc.get("warn"), acc.get("fail"), os.path.basename(acc.get("raw_file") or "")))
    if ver.get("env"):
        lines.append("- 生成的 %s：" % ver["env"].get("file"))
        for it in ver["env"].get("items", []):
            if it["type"] == "not_contain":
                lines.append("  - %s：%d 处%s" % (it["pattern"], it["count"], "（已去掉）" if it["count"] == 0 else ""))
            else:
                lines.append("  - %s -> %s" % (it["pattern"], it["value"]))
    rt = ver.get("runtime") or {}
    lines.append("- 服务 %s：%s，端口 %s %s，入口 %s → %s" % (
        ver.get("service"), rt.get("active"), rt.get("port"),
        "监听正常" if rt.get("listen") else "未监听", rt.get("entry_url"), rt.get("entry_http")))
    for ex in ver.get("extras") or []:
        lines.append("- %s（%s）：%s" % (ex.get("label"), ex.get("file"), "通过" if ex.get("pass") else "失败"))
    lines.append("")
    tail = task.get("redmine", {}).get("notes_tail") or "验证截图见附件。请更新包后验证。"
    lines.append(tail)
    return "\n".join(lines)


def upload_files(cfg, files):
    key = C.redmine_api_key(cfg)
    out = []
    for f in files:
        path = f["path"]
        fname = f.get("filename") or os.path.basename(path)
        url = BASE + "/uploads.json?filename=" + urllib.parse.quote(fname)
        code, body = C.curl(url, method="POST",
                            headers={"X-Redmine-API-Key": key, "Content-Type": "application/octet-stream"},
                            data_file=path, timeout=180)
        try:
            tok = json.loads(body)["upload"]["token"]
        except Exception:
            raise RuntimeError("上传附件失败 %s HTTP=%s %s" % (fname, code, body[:200]))
        out.append({"token": tok, "filename": fname, "content_type": "image/png"})
        C.log("upload ok", fname, tok)
    return out


def update_issue(cfg, issue, payload):
    key = C.redmine_api_key(cfg)
    tmp = os.path.join(os.environ.get("TEMP", r"C:\Users\majq1\AppData\Local\Temp"), "ivp_issue_%s.json" % issue)
    with io.open(tmp, "w", encoding="utf-8", newline="\n") as f:
        json.dump(payload, f, ensure_ascii=False)
    code, body = C.curl("%s/issues/%s.json" % (BASE, issue), method="PUT",
                        headers={"X-Redmine-API-Key": key, "Content-Type": "application/json; charset=utf-8"},
                        data_file=tmp, timeout=180)
    if code != 200:
        raise RuntimeError("Redmine 更新失败 HTTP=%s %s" % (code, body[:300]))
    return True


def get_issue(cfg, issue):
    key = C.redmine_api_key(cfg)
    code, body = C.curl("%s/issues/%s.json?include=journals,attachments" % (BASE, issue),
                        headers={"X-Redmine-API-Key": key}, timeout=120)
    if code != 200:
        raise RuntimeError("Redmine 读取失败 HTTP=%s" % code)
    return json.loads(body)["issue"]


def stage_report(task, cfg, state):
    ver = state["facts"].get("verify") or {}
    if not ver:
        raise RuntimeError("缺少 verify 结果")
    wd = task["workdir"]
    shots = ver.get("screenshots") or []
    uploads = upload_files(cfg, shots) if shots else []
    notes = (task.get("redmine") or {}).get("notes") or auto_notes(task, state)
    notes_path = os.path.join(wd, "redmine_notes.txt")
    with io.open(notes_path, "w", encoding="utf-8", newline="\n") as f:
        f.write(notes)
    issue_cfg = task.get("redmine") or {}
    payload = {"issue": {"notes": notes}}
    if issue_cfg.get("status_id"):
        payload["issue"]["status_id"] = issue_cfg["status_id"]
    if issue_cfg.get("assigned_to_id"):
        payload["issue"]["assigned_to_id"] = issue_cfg["assigned_to_id"]
    if uploads:
        payload["issue"]["uploads"] = uploads
    update_issue(cfg, task["issue"], payload)
    time.sleep(2)
    d = get_issue(cfg, task["issue"])
    res = {
        "status_id": (d.get("status") or {}).get("id"),
        "status_name": (d.get("status") or {}).get("name"),
        "assigned_to_id": (d.get("assigned_to") or {}).get("id"),
        "assigned_to_name": (d.get("assigned_to") or {}).get("name"),
        "attachments": [a.get("filename") for a in (d.get("attachments") or [])],
    }
    C.log("redmine after update:", json.dumps(res, ensure_ascii=False))
    return {"done": True, "facts": res}
