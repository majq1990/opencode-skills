# -*- coding: utf-8 -*-
"""阶段 jenkins：触发 oneinstall_v2_test 打包（RELEASE=false）→ 轮询结果 → 校验 code_test 包内容。"""
import io
import os
import re
import tarfile
import time
import hashlib

import ivp_common as C


def _auth(j):
    return "%s:%s" % (j["user"], j["token"])


def _parse_headers(path):
    out = {}
    if os.path.isfile(path):
        with io.open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                if ":" in line:
                    k, v = line.split(":", 1)
                    out[k.strip().lower()] = v.strip()
    return out


def _poll_queue(j, loc, timeout=600):
    base = j["base"].rstrip("/")
    url = loc if loc.endswith("/") else loc + "/"
    url = url + "api/json"
    t0 = time.time()
    while time.time() - t0 < timeout:
        code, body = C.curl(url, user=_auth(j), timeout=60)
        try:
            d = __import__("json").loads(body)
        except Exception:
            d = {}
        if d.get("cancelled"):
            raise RuntimeError("Jenkins 队列被取消: %s" % url)
        ex = d.get("executable") or {}
        if ex.get("number"):
            return int(ex["number"])
        if d.get("why"):
            C.log("  queue:", str(d.get("why"))[:120])
        time.sleep(5)
    raise RuntimeError("等待 Jenkins 队列超时: %s" % url)


def _find_build_by_console(j, start_num, expect_commit, timeout=300):
    """无 queue Location 时兜底：从 start_num 向后找 console 含 expected revision 的构建。"""
    base = j["base"].rstrip("/")
    job = j["job"]
    t0 = time.time()
    n = start_num
    while time.time() - t0 < timeout:
        code, body = C.curl("%s/job/%s/%d/consoleText" % (base, job, n), user=_auth(j), timeout=30)
        if expect_commit and expect_commit.lower() in body.lower():
            return n
        # 判断该号是否已经存在（404/空即尚未产生）
        if not body.strip():
            time.sleep(8)
            continue
        n += 1
        if n - start_num > 30:
            raise RuntimeError("找不到本次触发的构建（start=%d）" % start_num)
    raise RuntimeError("查找构建超时")


def trigger_and_wait(j, workdir, expect_commit=None, timeout=2400):
    base = j["base"].rstrip("/")
    job = j["job"]
    os.makedirs(workdir, exist_ok=True)

    code, body = C.curl("%s/job/%s/api/json?tree=nextBuildNumber" % (base, job), user=_auth(j), timeout=60)
    try:
        before_next = int(__import__("json").loads(body).get("nextBuildNumber") or 0)
    except Exception:
        before_next = 0

    hdr = os.path.join(workdir, "jenkins_trigger_headers.txt")
    code, body = C.curl("%s/job/%s/buildWithParameters?RELEASE=false" % (base, job),
                        method="POST", user=_auth(j), headers_file=hdr, timeout=60)
    C.log("jenkins trigger HTTP=%s" % code)
    if code not in (200, 201, 302):
        raise RuntimeError("Jenkins 触发失败 HTTP=%s body=%s" % (code, body[:300]))
    h = _parse_headers(hdr)
    loc = h.get("location")
    number = None
    if loc and "/queue/" in loc:
        number = _poll_queue(j, loc)
    if number is None:
        C.log(" 未取得 queue Location，按 commit 兜底查找构建号 ...")
        number = _find_build_by_console(j, before_next or 1, expect_commit)
    C.log("jenkins build =", number)

    # 等构建结束
    t0 = time.time()
    while time.time() - t0 < timeout:
        code, body = C.curl("%s/job/%s/%d/api/json?tree=building,result,duration,number" % (base, job, number),
                            user=_auth(j), timeout=60)
        try:
            d = __import__("json").loads(body)
        except Exception:
            d = {}
        if not d.get("building") and d.get("result"):
            result = d.get("result")
            dur = d.get("duration")
            C.log("build %s result=%s duration=%sms" % (number, result, dur))
            break
        time.sleep(15)
    else:
        raise RuntimeError("等待 Jenkins 构建超时 build=%s" % number)

    console_path = os.path.join(workdir, "jenkins_%d_console.txt" % number)
    code, body = C.curl("%s/job/%s/%d/consoleText" % (base, job, number), user=_auth(j), timeout=60)
    with io.open(console_path, "w", encoding="utf-8") as f:
        f.write(body)

    m = re.search(r"Checking out Revision ([0-9a-f]{7,40})", body)
    rev = m.group(1) if m else ""
    facts = {
        "build": number,
        "result": result,
        "duration_ms": dur,
        "checkout_revision": rev,
        "console_file": console_path,
    }
    if result != "SUCCESS":
        raise RuntimeError("Jenkins 构建失败 build=%s result=%s" % (number, result))
    if expect_commit and not rev.lower().startswith(expect_commit.lower()):
        raise RuntimeError("Jenkins checkout revision=%s 与期望 %s 不一致" % (rev, expect_commit))
    if "正式包" in body and "跳过" not in body and "[跳过]" not in body:
        raise RuntimeError("构建日志未显示跳过正式包发布，请检查 RELEASE 参数")
    return facts


def verify_code_test_pkg(cfg, task, workdir, facts):
    """从 oneops 下载 code_test 最新 code 包，校验 .VERSION 与断言。"""
    ops = cfg["oneops"]
    url = "%s/one/v2/code_test/oneinstall_v2-code_latest.tar.gz" % ops["host"].rstrip("/")
    mk = os.path.join(workdir, "code_latest.tar.gz")
    auth = "%s:%s" % (ops["user"], ops["password"])
    code, body = C.curl(url, user=auth, timeout=300, out_file=mk)
    if code != 200 or not os.path.isfile(mk):
        raise RuntimeError("下载 code_test 包失败 HTTP=%s" % code)
    md5 = hashlib.md5()
    with open(mk, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            md5.update(chunk)
    facts["code_pkg_md5"] = md5.hexdigest()
    facts["code_pkg_size"] = os.path.getsize(mk)

    asserts = (task.get("jenkins") or {}).get("code_asserts") or []
    with tarfile.open(mk, "r:gz") as tf:
        names = tf.getnames()
        ver_member = "oneinstall_v2/.VERSION"
        if ver_member in names:
            v = tf.extractfile(ver_member).read().decode("utf-8", "replace").strip()
            facts["code_version"] = v
        for a in asserts:
            fpath = a["file"]
            if fpath not in names:
                raise RuntimeError("code 包内缺少文件: %s" % fpath)
            content = tf.extractfile(fpath).read().decode("utf-8", "replace")
            contains = a.get("contains") or []
            if isinstance(contains, str):
                contains = [contains]
            not_contains = a.get("not_contains") or []
            if isinstance(not_contains, str):
                not_contains = [not_contains]
            for s in contains:
                if s not in content:
                    raise RuntimeError("code 包断言失败：%s 应包含 %r" % (fpath, s))
            for s in not_contains:
                if s in content:
                    raise RuntimeError("code 包断言失败：%s 不应包含 %r" % (fpath, s))
        facts["asserts"] = len(asserts)

    C.log("code_test 包校验通过 version=%s md5=%s" % (facts.get("code_version"), facts["code_pkg_md5"]))
    return facts


def stage(task, cfg, state):
    j = dict(cfg["jenkins"])
    j.update((task.get("jenkins") or {}))
    wd = os.path.join(task["workdir"], "jenkins")
    facts = trigger_and_wait(j, wd, expect_commit=j.get("expect_commit"))
    verify_code_test_pkg(cfg, task, wd, facts)
    return {"done": True, "facts": facts}
