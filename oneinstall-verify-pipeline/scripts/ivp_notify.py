# -*- coding: utf-8 -*-
"""钉钉私信通知（dws 本机 CLI；中文经文件 + 参数由 Python subprocess 直接传 node）。"""
import os

import ivp_common as C

NODE = r"C:\Program Files\nodejs\node.exe"
DWS = r"C:\Users\majq1\AppData\Roaming\npm\node_modules\dingtalk-workspace-cli\bin\dws.js"


def send_text(open_id, text):
    rc, out, err = C.sh([NODE, DWS, "chat", "message", "send",
                         "--open-dingtalk-id", open_id, "--content", text, "--yes", "--format", "json"], timeout=180)
    ok = '"ok": true' in out or '"ok":true' in out
    C.log("dingtalk ->", open_id[:16], "rc=%s ok=%s" % (rc, ok))
    return ok


def auto_message(task, state):
    issue = task.get("issue")
    ver = state["facts"].get("verify") or {}
    jen = state["facts"].get("jenkins") or {}
    lines = ["### %s %s 已完成并批回" % (issue, task.get("title", "")), ""]
    lines.append("- 提交已合入 main：%s" % ((jen.get("checkout_revision") or "")[:10]))
    lines.append("- Jenkins oneinstall_v2_test #%s %s，测试包 %s" % (jen.get("build"), jen.get("result"), jen.get("code_version")))
    acc = ver.get("acceptance") or {}
    lines.append("- dev 包部署验收：PASS=%s WARN=%s FAIL=%s" % (acc.get("pass"), acc.get("warn"), acc.get("fail")))
    lines.append("- %s env 断言：%s" % (ver.get("service"), "通过" if (ver.get("env") or {}).get("pass") else "失败"))
    lines.append("- 案件已附验证截图：https://faq.egova.com.cn:7787/issues/%s" % issue)
    tail = (task.get("notify") or {}).get("tail")
    if tail:
        lines.append("")
        lines.append(tail)
    return "\n".join(lines)


def send_for_task(task, state):
    notify = task.get("notify") or {}
    oids = notify.get("open_ids") or []
    if not oids:
        C.log("notify: 未配置钉钉接收人，跳过")
        return {"sent": 0}
    text = notify.get("message") or auto_message(task, state)
    n = 0
    for oid in oids:
        if send_text(oid, text):
            n += 1
    return {"sent": n, "text": text}
