#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""oneinstall-verify-pipeline：一键部署调整后的验证流水线（端到端编排）。

流程阶段：
  jenkins → ecs → dl → init → deploy → verify → report → release

用法：
  python pipeline.py run --task D:\\opencode\\file\\<date>\\oneinstall_verify_<issue>\\task.json
  python pipeline.py run --task task.json --from deploy          # 从某阶段续跑
  python pipeline.py run --task task.json --to verify --keep-servers
  python pipeline.py status --task task.json
  python pipeline.py release --task task.json

状态：<workdir>/state.json（可断点续跑）；失败/完成后默认 finally 释放 ECS（--keep-servers 保留）。
"""
import argparse
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import ivp_common as C  # noqa: E402
import ivp_deploy  # noqa: E402
import ivp_ecs  # noqa: E402
import ivp_jenkins  # noqa: E402
import ivp_nodes  # noqa: E402
import ivp_notify  # noqa: E402
import ivp_redmine  # noqa: E402
import ivp_verify  # noqa: E402

STAGES = ["jenkins", "ecs", "dl", "init", "deploy", "verify", "report", "release"]


def _run_stage(name, task, cfg, state):
    if name == "jenkins":
        return ivp_jenkins.stage(task, cfg, state)
    if name == "ecs":
        return ivp_ecs.stage(task, cfg, state)
    if name == "dl":
        return ivp_nodes.stage_dl(task, cfg, state)
    if name == "init":
        return ivp_deploy.stage_init(task, cfg, state)
    if name == "deploy":
        return ivp_deploy.stage_deploy(task, cfg, state)
    if name == "verify":
        return ivp_verify.stage_verify(task, cfg, state)
    if name == "report":
        r = ivp_redmine.stage_report(task, cfg, state)
        nt = ivp_notify.send_for_task(task, state)
        r["facts"]["notify"] = nt
        return r
    if name == "release":
        nodes = state["facts"].get("nodes") or []
        ecs = dict(cfg["ecs"])
        ecs.update(state["facts"].get("ecs") or {})
        ivp_ecs.release(ecs, nodes)
        return {"done": True, "facts": {}}
    raise ValueError("未知阶段: %s" % name)


def do_release(task, cfg, state):
    if C.stage_done(state, "release"):
        return
    nodes = state["facts"].get("nodes") or []
    if not nodes:
        C.log("没有待释放的 nodes，跳过")
        return
    ecs = dict(cfg["ecs"])
    ecs.update(state["facts"].get("ecs") or {})
    ivp_ecs.release(ecs, nodes)
    state["stages"]["release"] = {"done": True, "at": time.strftime("%Y-%m-%d %H:%M:%S")}
    C.save_state(task, state)


def cmd_run(args):
    task = C.load_task(args.task)
    cfg = C.load_config()
    state = C.load_state(task)
    start = args.start or STAGES[0]
    end = args.to or STAGES[-1]
    if start not in STAGES or end not in STAGES:
        raise SystemExit("阶段名必须是 %s 之一" % STAGES)
    i0, i1 = STAGES.index(start), STAGES.index(end)
    if i1 < i0:
        raise SystemExit("--to 不能早于 --from")

    C.log("pipeline start issue=%s range=%s..%s workdir=%s" % (task.get("issue"), start, end, task["workdir"]))
    keep = args.keep_servers
    rc = 0
    try:
        for name in STAGES[i0:i1 + 1]:
            if C.stage_done(state, name) and not args.force:
                C.log("[skip] %s 已完成（--force 可重跑）" % name)
                continue
            t0 = time.time()
            C.log("[stage] %s ..." % name)
            ret = _run_stage(name, task, cfg, state)
            facts = ret.get("facts") or {}
            if name == "verify":
                state["facts"]["verify"] = facts
            else:
                state["facts"].update(facts)
            state["stages"][name] = {"done": True, "at": time.strftime("%Y-%m-%d %H:%M:%S")}
            C.save_state(task, state)
            C.log("[stage] %s done in %ds" % (name, int(time.time() - t0)))

            if name == "verify" and not facts.get("all_pass"):
                C.log("verify all_pass=False，请查看 state.json -> facts.verify；继续生成报告须人工确认")
                if not args.allow_verify_fail:
                    raise RuntimeError("验证未全部通过（--allow-verify-fail 可强制继续）")
    except Exception as e:
        C.log("FAILED:", str(e))
        rc = 1
    finally:
        if not keep and not C.stage_done(state, "release") and (state["facts"].get("nodes")):
            C.log("finally: 释放 ECS 验证机（--keep-servers 可保留）")
            try:
                do_release(task, cfg, state)
            except Exception as e:
                C.log("release 失败（请手工释放）:", str(e)[:200])
    return rc


def cmd_release(args):
    task = C.load_task(args.task)
    cfg = C.load_config()
    state = C.load_state(task)
    do_release(task, cfg, state)
    return 0


def cmd_status(args):
    task = C.load_task(args.task)
    state = C.load_state(task)
    print("issue:", task.get("issue"), "| workdir:", task["workdir"])
    for s in STAGES:
        d = (state.get("stages") or {}).get(s) or {}
        print("  %-8s %s %s" % (s, "DONE" if d.get("done") else "-", d.get("at", "")))
    f = state.get("facts") or {}
    if f.get("nodes"):
        for n in f["nodes"]:
            print("  node%d %s pub=%s priv=%s" % (n["index"], n.get("name"), n.get("public_ip"), n.get("private_ip")))
    jen = f.get("jenkins") or {}
    if jen:
        print("  jenkins build=%s result=%s rev=%s ver=%s" % (jen.get("build"), jen.get("result"),
                                                             (jen.get("checkout_revision") or "")[:10], jen.get("code_version")))
    ver = f.get("verify") or {}
    if ver:
        print("  verify all_pass=%s service=%s" % (ver.get("all_pass"), ver.get("service")))
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="oneinstall-verify-pipeline")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("run")
    p.add_argument("--task", required=True)
    p.add_argument("--from", dest="start", default=None)
    p.add_argument("--to", dest="to", default=None)
    p.add_argument("--force", action="store_true", help="重跑已完成阶段")
    p.add_argument("--keep-servers", action="store_true", help="结束时保留 ECS（默认 finally 释放）")
    p.add_argument("--allow-verify-fail", action="store_true")
    p.set_defaults(func=cmd_run)

    p = sub.add_parser("release")
    p.add_argument("--task", required=True)
    p.set_defaults(func=cmd_release)

    p = sub.add_parser("status")
    p.add_argument("--task", required=True)
    p.set_defaults(func=cmd_status)

    args = ap.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
