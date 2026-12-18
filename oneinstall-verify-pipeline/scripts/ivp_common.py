# -*- coding: utf-8 -*-
"""oneinstall-verify-pipeline 公共工具：配置加载 / curl / SSH / JSON 读写。"""
import io
import json
import os
import subprocess
import sys
import time
from datetime import datetime

try:
    import paramiko
except Exception:  # pragma: no cover
    paramiko = None

CONFIG_PATH = os.environ.get("IVP_CONFIG", r"D:\opencode\config\oneinstall-verify.json")
OPENCODE_JSON = r"D:\opencode\config\opencode.json"


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def load_json(path, default=None):
    try:
        with io.open(path, encoding="utf-8-sig") as f:
            return json.load(f)
    except Exception:
        return default


def save_json(path, obj):
    d = os.path.dirname(path)
    if d and not os.path.isdir(d):
        os.makedirs(d, exist_ok=True)
    with io.open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(obj, f, ensure_ascii=False, indent=2)


def load_config():
    cfg = load_json(CONFIG_PATH)
    if not cfg:
        raise SystemExit("缺少流水线配置: %s（参考 scripts/config.example.json 创建）" % CONFIG_PATH)
    return cfg


def redmine_api_key(cfg=None):
    if cfg and cfg.get("redmine_api_key"):
        return cfg["redmine_api_key"]
    oc = load_json(OPENCODE_JSON) or {}
    return ((oc.get("mcp") or {}).get("redmine") or {}).get("environment", {}).get("REDMINE_API_KEY")


def _decode(b):
    return (b or b"").decode("utf-8", "replace")


def sh(cmd, timeout=120, input_text=None):
    """运行本地命令，返回 (rc, stdout, stderr)。cmd 为 list。"""
    try:
        inp = input_text.encode("utf-8") if input_text is not None else None
        r = subprocess.run(cmd, input=inp, capture_output=True, timeout=timeout)
        return r.returncode, _decode(r.stdout), _decode(r.stderr)
    except subprocess.TimeoutExpired as e:
        return 124, _decode(e.stdout), "timeout"


def curl(url, method=None, headers=None, user=None, data_file=None, data_bytes=None,
         timeout=120, out_file=None, headers_file=None, extra=None, raw=False):
    """curl 封装（-k）。返回 (http_code, body_text)。raw=True 时不追加 -w，body 为 stdout 原始文本。"""
    args = ["curl.exe", "-sS", "-k", "-m", str(timeout)]
    if method:
        args += ["-X", method]
    if user:
        args += ["-u", user]
    for k, v in (headers or {}).items():
        args += ["-H", "%s: %s" % (k, v)]
    if out_file:
        args += ["-o", out_file]
    if headers_file:
        args += ["-D", headers_file]
    tmp_data = None
    if data_file:
        args += ["--data-binary", "@" + data_file]
    elif data_bytes is not None:
        tmp_data = os.path.join(os.environ.get("TEMP", r"C:\Users\majq1\AppData\Local\Temp"),
                                "ivp_data_%d.bin" % os.getpid())
        with open(tmp_data, "wb") as f:
            f.write(data_bytes if isinstance(data_bytes, bytes) else str(data_bytes).encode("utf-8"))
        args += ["--data-binary", "@" + tmp_data]
    if extra:
        args += list(extra)
    marker = "\n__IVP_HTTP__%{http_code}"
    if not raw:
        args += ["-w", marker]
    args.append(url)
    rc, out, err = sh(args, timeout=timeout + 30)
    if tmp_data:
        try:
            os.remove(tmp_data)
        except Exception:
            pass
    code = 0
    body = out
    if not raw:
        i = out.rfind("\n__IVP_HTTP__")
        if i >= 0:
            code = int(out[i + len("\n__IVP_HTTP__"):].strip() or 0)
            body = out[:i]
    return code, body


# ---------------- SSH ----------------

def ssh(ip, password=None, timeout=25):
    if paramiko is None:
        raise RuntimeError("缺少 paramiko 模块，无法 SSH")
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    kw = dict(username="root", timeout=timeout, banner_timeout=30, auth_timeout=30)
    if password:
        kw.update(password=password, look_for_keys=False, allow_agent=False)
    c.connect(ip, **kw)
    tr = c.get_transport()
    if tr is not None:
        tr.set_keepalive(30)
    return c


def srun(c, cmd, timeout=120):
    _, o, e = c.exec_command(cmd, timeout=timeout)
    return _decode(o.read()), _decode(e.read())


def srun_ip(ip, cmd, timeout=120, password=None):
    c = ssh(ip, password=password)
    try:
        return srun(c, cmd, timeout=timeout)
    finally:
        c.close()


def put_text(c, remote_path, content):
    s = c.open_sftp()
    with s.open(remote_path, "w") as f:
        f.write(content)
    s.close()


def put_file(c, local_path, remote_path):
    s = c.open_sftp()
    s.put(local_path, remote_path)
    s.close()


# ---------------- 任务/状态 ----------------

def load_task(task_path):
    task = load_json(task_path)
    if not task:
        raise SystemExit("无法读取任务文件: %s" % task_path)
    if "issue" not in task or "workdir" not in task:
        raise SystemExit("任务文件必须包含 issue 与 workdir")
    os.makedirs(task["workdir"], exist_ok=True)
    return task


def state_path(task):
    return os.path.join(task["workdir"], "state.json")


def load_state(task):
    st = load_json(state_path(task)) or {}
    st.setdefault("issue", task.get("issue"))
    st.setdefault("stages", {})
    st.setdefault("facts", {})
    return st


def save_state(task, st):
    save_json(state_path(task), st)


def stage_done(st, name):
    return bool((st.get("stages") or {}).get(name, {}).get("done"))
