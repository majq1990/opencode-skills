#!/usr/bin/env python3
"""rrun.py — 远程执行/传文件（Windows 无 sshpass 时的标准通道；qijian-deploy 依赖）
用法：
  python rrun.py exec <host> --cmd "命令"
  python rrun.py put  <host> <本地文件> <远端路径>
  python rrun.py get  <host> <远端文件> <本地路径>
  python rrun.py stdin <host> --cmd "命令" --input 本地文件   # 文件内容喂给远端 stdin
静默元数据（D9，供 manifest 等“stdout 只要远端输出”的场景）：
  --no-rc       不打印 [rc=N]
  --no-stderr   不打印 [stderr] 段（退出码语义不变）
环境变量：QJ_PASS / ROOT_PASS（无默认，必配其一）、QJ_USER（默认 root）、
QJ_PASS_FILE / ROOT_PASS_FILE（默认 ~/.qijian/root_pass）
注意：paramiko AutoAddPolicy 跳过 SSH 主机指纹校验（内网一次性环境，可接受）；
host 必须匹配 IPv4 正则；命令由本地可信脚本传入。远端回显中出现口令时自动打码。
"""
import os
import re
import sys
import argparse

import paramiko

IP_RE = re.compile(r"^\d{1,3}(\.\d{1,3}){3}$")
_SECRET = ""


def read_password() -> str:
    """口令来源（D15，按优先级）：QJ_PASS → ROOT_PASS 环境变量 →
    QJ_PASS_FILE / ROOT_PASS_FILE → ~/.qijian/root_pass。
    不再内置任何硬编码默认口令；全部缺失时直接拒绝执行。"""
    for key in ("QJ_PASS", "ROOT_PASS"):
        val = os.environ.get(key, "").strip()
        if val:
            return val
    paths = []
    for key in ("QJ_PASS_FILE", "ROOT_PASS_FILE"):
        p = os.environ.get(key)
        if p and p not in paths:
            paths.append(p)
    default_path = os.path.expanduser("~/.qijian/root_pass")
    if default_path not in paths:
        paths.append(default_path)
    for path in paths:
        try:
            with open(path, "r", encoding="utf-8-sig") as fh:
                val = fh.readline().strip()
        except OSError:
            continue
        if val:
            return val
    raise SystemExit(
        "[FATAL] 未配置 SSH 口令：export QJ_PASS/ROOT_PASS，"
        "或写入 QJ_PASS_FILE/ROOT_PASS_FILE（默认 ~/.qijian/root_pass，600）")


def redact(text: str) -> str:
    """把口令从远端回显里抹掉，避免口令进入日志。"""
    if _SECRET and text:
        return text.replace(_SECRET, "***")
    return text


def conn(host):
    if not IP_RE.match(host):
        raise SystemExit(f"非法主机地址: {host}")
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    c.connect(
        host,
        port=22,
        username=os.environ.get("QJ_USER", "root"),
        password=_SECRET,
        timeout=25,
        banner_timeout=30,
        auth_timeout=30,
        allow_agent=False,
        look_for_keys=False,
    )
    return c


def main():
    global _SECRET
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=["exec", "put", "get", "stdin"])
    ap.add_argument("host")
    ap.add_argument("paths", nargs="*")
    ap.add_argument("--cmd", default="")
    ap.add_argument("--input", default="")
    ap.add_argument("--no-rc", action="store_true",
                    help="不打印 [rc=N] 元数据（stdout 只保留远端命令输出）")
    ap.add_argument("--no-stderr", action="store_true",
                    help="不打印 [stderr] 段（仍保留退出码语义）")
    a = ap.parse_args()

    _SECRET = read_password()
    c = conn(a.host)
    try:
        if a.action == "exec":
            _in, out, err = c.exec_command(a.cmd, timeout=3600)
            o = out.read().decode("utf-8", "replace")
            e = err.read().decode("utf-8", "replace")
            rc = out.channel.recv_exit_status()
            sys.stdout.write(redact(o))
            if e.strip() and not a.no_stderr:
                sys.stdout.write("\n[stderr]\n" + redact(e))
            if not a.no_rc:
                sys.stdout.write(f"\n[rc={rc}]\n")
            sys.exit(0 if rc == 0 else 1)
        elif a.action == "stdin":
            data = open(a.input, "rb").read()
            _in, out, err = c.exec_command(a.cmd, timeout=3600)
            _in.write(data)
            _in.channel.shutdown_write()
            sys.stdout.write(redact(out.read().decode("utf-8", "replace")))
            e = err.read().decode("utf-8", "replace")
            if e.strip() and not a.no_stderr:
                sys.stdout.write("\n[stderr]\n" + redact(e))
            rc = out.channel.recv_exit_status()
            if not a.no_rc:
                sys.stdout.write(f"\n[rc={rc}]\n")
        elif a.action == "put":
            sftp = c.open_sftp()
            sftp.put(a.paths[0], a.paths[1])
            sftp.close()
            print(f"put OK: {a.paths[0]} -> {a.paths[1]}")
        elif a.action == "get":
            sftp = c.open_sftp()
            sftp.get(a.paths[0], a.paths[1])
            sftp.close()
            print(f"get OK: {a.paths[0]} -> {a.paths[1]}")
    finally:
        c.close()


if __name__ == "__main__":
    main()
