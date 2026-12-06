#!/usr/bin/env python3
"""deploy_record.py — A 链 K5：部署记录（本地 md，默认不发布）

输入（全部可选，缺哪个就在记录里写「待确认」）：
  RUN_DIR/SUMMARY.md          auto_deploy.sh 生成的总结
  RUN_DIR/instances.txt       公网/私网 IP 清单（RUN_DIR 优先，回退 WORKDIR）
  RUN_DIR/result.json         probe 的 update_aitable 汇总
  RUN_DIR/parsed.json         probe 解析结果（software_versions）
  RUN_DIR/provenance.json     K3 包归属推导
  RUN_DIR/manifest.tsv        node1 du -b /root/*.tar.gz
  RUN_DIR/acceptance_skill.log  验收日志（取最后一行「结果:」）

行为：
  - 总是写本地 deploy_record.md（--out，默认 RUN_DIR/deploy_record.md）
  - 默认只写本地，不发布；--publish 才调 `dws doc create --name --content-file`
  - 发布双钥匙（缺一即强制只写本地）：
      1) --approve-publish approval_deploy_doc.json：scope=deploy_doc、run_id 匹配、24h 内
      2) 环境变量 SECOPS_PUBLISH=1

dws 传输复用 update_aitable.dws_call（Windows 自动走 node .../dws.js），本脚本不自建 subprocess。

退出码：0 成功（含 gate 拦截只写本地）；2 参数错误；3 发布失败（本地 md 已保留）
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
# dws 传输复用 xinchuang-pkg-probe 的 update_aitable.py（跨 skill，显式加路径）
PROBE_SCRIPTS = Path(os.environ.get(
    "XINCHUANG_SCRIPTS", "C:/Users/majq1/.agents/skills/xinchuang-pkg-probe/scripts"))
sys.path.insert(0, str(SCRIPT_DIR))
sys.path.insert(0, str(PROBE_SCRIPTS))
import update_aitable as ua  # noqa: E402  dws 传输复用

PENDING = "待确认"


# ---------------------------------------------------------------------------
# 读取输入
# ---------------------------------------------------------------------------
def read_text(path: Path | None) -> str:
    if not path or not path.is_file():
        return ""
    try:
        return path.read_text(encoding="utf-8-sig", errors="replace")
    except OSError:
        return ""


def read_json(path: Path | None) -> dict:
    txt = read_text(path)
    if not txt.strip():
        return {}
    try:
        data = json.loads(txt)
        return data if isinstance(data, dict) else {}
    except json.JSONDecodeError:
        return {}


def first_existing(*paths: Path | None) -> Path | None:
    for p in paths:
        if p and p.is_file():
            return p
    return None


def parse_instances(txt: str) -> list[dict]:
    out = []
    for line in txt.splitlines():
        parts = line.split()
        if len(parts) >= 2 and re.match(r"^\d{1,3}(\.\d{1,3}){3}$", parts[0]):
            out.append({"public": parts[0], "private": parts[1]})
        elif len(parts) == 1 and re.match(r"^\d{1,3}(\.\d{1,3}){3}$", parts[0]):
            out.append({"public": parts[0], "private": PENDING})
    return out


def last_acceptance(path: Path | None) -> str:
    txt = read_text(path)
    hits = [ln.strip() for ln in txt.splitlines() if "结果:" in ln]
    return hits[-1] if hits else PENDING


# ---------------------------------------------------------------------------
# 记录生成
# ---------------------------------------------------------------------------
def build_markdown(ctx: dict) -> str:
    run_id = ctx["run_id"]
    now = dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    summary = ctx["summary"] or PENDING
    instances = ctx["instances"]
    parsed = ctx["parsed"]
    result = ctx["result"]
    prov = ctx["provenance"]
    manifest = ctx["manifest"]

    lines: list[str] = []
    lines.append(f"# 部署记录 {run_id}")
    lines.append("")
    lines.append(f"- 生成时间：{now}")
    lines.append(f"- RUN_ID：{run_id}")
    lines.append(f"- 工作目录：{ctx['workdir']}")
    lines.append(f"- RUN_DIR：{ctx['run_dir']}")
    lines.append("")

    lines.append("## 1. 部署摘要（SUMMARY.md）")
    lines.append("")
    if ctx["summary"]:
        lines.append("```text")
        lines.append(ctx["summary"].rstrip())
        lines.append("```")
    else:
        lines.append(f"{PENDING}（未找到 SUMMARY.md）")
    lines.append("")

    lines.append("## 2. 节点")
    lines.append("")
    if instances:
        lines.append("| # | 公网 IP | 私网 IP |")
        lines.append("|---|---|---|")
        for i, ins in enumerate(instances, 1):
            lines.append(f"| {i} | {ins['public']} | {ins['private']} |")
    else:
        lines.append(f"{PENDING}（未找到 instances.txt）")
    lines.append("")

    lines.append("## 3. 验收")
    lines.append("")
    lines.append(f"- 验收摘要：{ctx['accline']}")
    lines.append(f"- 验收日志：{ctx['acceptance_log'] or PENDING}")
    lines.append("")

    lines.append("## 4. 包清单（node1 /root/*.tar.gz）")
    lines.append("")
    pkgs = ctx["manifest_pkgs"]
    if pkgs:
        lines.append(f"- 包数量：{len(pkgs)}")
        lines.append(f"- 总大小：{sum(p['bytes'] for p in pkgs) / (1024 ** 3):.2f} GiB")
        lines.append("")
        lines.append("| 包 | 字节 |")
        lines.append("|---|---|")
        for p in pkgs:
            lines.append(f"| {Path(p['path']).name} | {p['bytes']} |")
    else:
        lines.append(f"{PENDING}（未找到 manifest.tsv）")
    lines.append("")

    lines.append("## 5. 版本探测（probe）")
    lines.append("")
    lines.append(f"- batch：{result.get('batch', PENDING)}")
    lines.append(f"- os_key：{result.get('os_key', PENDING)}")
    lines.append(f"- os_field：{result.get('os_field', PENDING)}")
    matrix = result.get("matrix") or {}
    if isinstance(matrix, dict) and matrix:
        lines.append("- 矩阵写入：" + "，".join(f"{k}={v}" for k, v in matrix.items()))
    findings = result.get("findings") or {}
    if isinstance(findings, dict) and findings:
        lines.append("- 问题表：" + "，".join(f"{k}={v}" for k, v in findings.items()))
    versions = parsed.get("software_versions") or {}
    if isinstance(versions, dict) and versions:
        lines.append("")
        lines.append("| 软件 | 实测版本 |")
        lines.append("|---|---|")
        for sw, ver in versions.items():
            lines.append(f"| {sw} | {ver} |")
    if not result and not versions:
        lines.append(f"{PENDING}（未找到 result.json / parsed.json）")
    lines.append("")

    lines.append("## 6. 包归属（provenance）")
    lines.append("")
    psum = prov.get("summary") or {}
    if psum:
        lines.append(f"- 矩阵行：{prov.get('matrix_rows', PENDING)}，可归属：{prov.get('covered', PENDING)}")
        lines.append(f"- matched={psum.get('matched', 0)} os_source={psum.get('os_source', 0)} "
                     f"unmatched={psum.get('unmatched', 0)} 路径待确认={psum.get('pending_path', 0)}")
        rows = prov.get("rows") or []
        if rows:
            lines.append("")
            lines.append("| 软件 | status | 一键包归属 | 包内路径 | confidence |")
            lines.append("|---|---|---|---|---|")
            for r in rows:
                lines.append(f"| {r.get('software', '')} | {r.get('status', '')} | "
                             f"{r.get('owner_package', PENDING)} | {r.get('inner_path', PENDING)} | "
                             f"{r.get('confidence', '')} |")
        conflicts = prov.get("conflicts") or []
        if conflicts:
            lines.append("")
            lines.append("**口径冲突（需人工裁决）**")
            for c in conflicts:
                detail = c.get("detail")
                if isinstance(detail, list):
                    detail = "；".join(str(d) for d in detail)
                lines.append(f"- {c.get('software')} ({c.get('recordId')}): {detail}")
    else:
        lines.append(f"{PENDING}（未找到 provenance.json）")
    lines.append("")

    lines.append("## 7. 结论")
    lines.append("")
    lines.append(f"- 部署结论：{ctx['final_line']}")
    lines.append(f"- 探测结论：{ctx['probe_line']}")
    lines.append(f"- 在线文档：{PENDING}（未发布；--publish + 审批双钥匙后才创建）")
    lines.append("")
    return "\n".join(lines)


def final_line_from_summary(summary: str) -> str:
    for ln in summary.splitlines():
        if ln.startswith("结束状态："):
            return ln.split("：", 1)[1].strip() or PENDING
    return PENDING


# ---------------------------------------------------------------------------
# 发布（双钥匙）
# ---------------------------------------------------------------------------
def parse_time(s: str) -> dt.datetime | None:
    s = (s or "").strip()
    if not s:
        return None
    for fmt in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M", "%Y-%m-%d"):
        try:
            return dt.datetime.strptime(s, fmt)
        except ValueError:
            continue
    try:
        return dt.datetime.fromisoformat(s.replace("Z", "+00:00")).replace(tzinfo=None)
    except ValueError:
        return None


def check_approval(path: Path | None, run_id: str) -> tuple[bool, str]:
    if not path or not path.is_file():
        return False, "缺 approval_deploy_doc.json"
    data = read_json(path)
    if data.get("scope") != "deploy_doc":
        return False, f"scope={data.get('scope')!r}，要求 deploy_doc"
    if str(data.get("run_id", "")) != run_id:
        return False, f"run_id={data.get('run_id')!r} 与本次 {run_id} 不一致"
    if not str(data.get("approved_by", "")).strip():
        return False, "缺 approved_by"
    now = dt.datetime.now()
    exp = parse_time(str(data.get("expires_at", "")))
    if exp and now > exp:
        return False, f"已过期（expires_at={exp}）"
    appr = parse_time(str(data.get("approved_at", "")))
    if appr and (now - appr) > dt.timedelta(hours=24):
        return False, f"approval 超过 24h（approved_at={appr}）"
    if not exp and not appr:
        return False, "缺 approved_at / expires_at，无法判断有效期"
    return True, "ok"


def safe_doc_name(name: str) -> str:
    cleaned = re.sub(r"[\x00-\x1f\x7f]", "", name).strip()
    return cleaned[:120] or "部署记录"


def extract_url(data: dict) -> str:
    def walk(obj):
        if isinstance(obj, dict):
            for k in ("url", "docUrl", "documentUrl", "doc_url", "link"):
                v = obj.get(k)
                if isinstance(v, str) and v.startswith("http"):
                    return v
            for v in obj.values():
                found = walk(v)
                if found:
                    return found
        elif isinstance(obj, list):
            for v in obj:
                found = walk(v)
                if found:
                    return found
        return ""

    return walk(data)


def publish_doc(name: str, content_file: Path, folder: str) -> tuple[int, str]:
    args = ["doc", "create", "--name", safe_doc_name(name),
            "--content-file", str(content_file), "--yes"]
    if folder:
        args += ["--folder", folder]
    for a in args:
        if any(ord(ch) < 32 for ch in a):
            return 2, f"参数含控制字符: {a!r}"
    data = ua.dws_call(args)
    if data is None:
        return 3, "dws doc create 失败（详见 stderr）"
    url = extract_url(data)
    return 0, url or json.dumps(data, ensure_ascii=False)[:400]


# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    except Exception:
        pass

    ap = argparse.ArgumentParser(description="部署记录：本地 md（默认）+ 可选 dws doc 发布")
    ap.add_argument("--run-id", default=os.environ.get("RUN_ID", ""))
    ap.add_argument("--workdir", default=os.environ.get("WORKDIR", ""))
    ap.add_argument("--run-dir", default=os.environ.get("RUN_DIR", ""))
    ap.add_argument("--summary", help="SUMMARY.md 路径")
    ap.add_argument("--instances", help="instances.txt 路径")
    ap.add_argument("--result", help="probe result.json 路径")
    ap.add_argument("--parsed", help="probe parsed.json 路径")
    ap.add_argument("--provenance", help="provenance.json 路径")
    ap.add_argument("--manifest", help="manifest.tsv 路径")
    ap.add_argument("--acceptance-log", help="acceptance_skill.log 路径")
    ap.add_argument("--out", help="本地 md 输出路径")
    ap.add_argument("--dry-run", action="store_true", help="只打印，不发布（仍写本地 md）")
    ap.add_argument("--publish", action="store_true", help="发布到钉钉文档（需审批双钥匙）")
    ap.add_argument("--approve-publish", help="approval_deploy_doc.json 路径")
    ap.add_argument("--folder", default="", help="目标文档文件夹 nodeId/URL（可选）")
    args = ap.parse_args()

    if not args.publish and args.dry_run:
        pass

    run_id = args.run_id.strip()
    workdir = Path(args.workdir) if args.workdir else None
    run_dir = Path(args.run_dir) if args.run_dir else (
        workdir / "runs" / run_id if workdir and run_id else None
    )
    if not run_id:
        run_id = run_dir.name if run_dir else "未提供"
    if run_dir is None:
        print("[ERR] 需要 --run-dir 或（--workdir + --run-id）", file=sys.stderr)
        return 2

    summary_path = Path(args.summary) if args.summary else (run_dir / "SUMMARY.md")
    instances_path = Path(args.instances) if args.instances else first_existing(
        run_dir / "instances.txt",
        workdir / "instances.txt" if workdir else None,
    )
    result_path = Path(args.result) if args.result else (run_dir / "result.json")
    parsed_path = Path(args.parsed) if args.parsed else (run_dir / "parsed.json")
    prov_path = Path(args.provenance) if args.provenance else (run_dir / "provenance.json")
    manifest_path = Path(args.manifest) if args.manifest else (run_dir / "manifest.tsv")
    acceptance_path = Path(args.acceptance_log) if args.acceptance_log else first_existing(
        run_dir / "acceptance_skill.log",
        workdir / "acceptance_skill.log" if workdir else None,
    )
    out_path = Path(args.out) if args.out else (run_dir / "deploy_record.md")

    summary = read_text(summary_path)
    result = read_json(result_path)
    parsed = read_json(parsed_path)
    prov = read_json(prov_path)

    manifest_pkgs = []
    mtxt = read_text(manifest_path)
    for line in mtxt.splitlines():
        m = re.match(r"^(\d+)\s+(/\S.*)$", line.strip())
        if m:
            manifest_pkgs.append({"bytes": int(m.group(1)), "path": m.group(2)})

    probe_line = PENDING
    if result:
        probe_line = f"batch={result.get('batch', PENDING)} os_key={result.get('os_key', PENDING)}"
    elif parsed:
        probe_line = f"os_key={parsed.get('os_key', PENDING)}（仅 parsed.json，无写表汇总）"

    ctx = {
        "run_id": run_id,
        "workdir": str(workdir or PENDING),
        "run_dir": str(run_dir),
        "summary": summary,
        "instances": parse_instances(read_text(instances_path)),
        "parsed": parsed,
        "result": result,
        "provenance": prov,
        "manifest": manifest_path,
        "manifest_pkgs": manifest_pkgs,
        "accline": last_acceptance(acceptance_path),
        "acceptance_log": str(acceptance_path) if acceptance_path else "",
        "final_line": final_line_from_summary(summary),
        "probe_line": probe_line,
    }

    md = build_markdown(ctx)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(md, encoding="utf-8", newline="\n")
    print(f"[+] 本地部署记录 → {out_path}", file=sys.stderr)

    if args.dry_run or not args.publish:
        print(md)
        if args.publish and not args.dry_run:
            pass
        print("[未发布] 默认只写本地 md；发布需 --publish + approval + SECOPS_PUBLISH=1",
              file=sys.stderr)
        return 0

    # ---- 发布双钥匙 ----
    if os.environ.get("SECOPS_PUBLISH") != "1":
        print("[gate] SECOPS_PUBLISH != 1，强制只写本地 md，不发布", file=sys.stderr)
        print(md)
        return 0
    ok, why = check_approval(Path(args.approve_publish) if args.approve_publish else None, run_id)
    if not ok:
        print(f"[gate] approval 不通过（{why}），强制只写本地 md，不发布", file=sys.stderr)
        print(md)
        return 0

    doc_name = f"部署记录-{run_id}"
    rc, info = publish_doc(doc_name, out_path, args.folder)
    if rc != 0:
        print(f"[ERR] 发布失败（本地 md 已保留 {out_path}）: {info}", file=sys.stderr)
        return 3
    url = info if info.startswith("http") else ""
    print(json.dumps({"published": True, "name": doc_name, "url": url or info},
                     ensure_ascii=False))
    print(f"[+] 在线文档：{url or info}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
