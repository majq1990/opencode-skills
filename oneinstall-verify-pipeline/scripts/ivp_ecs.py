# -*- coding: utf-8 -*-
"""阶段 ecs：采购 / 查询 / 释放阿里云 ECS 验证机（抢占式，默认 3 台）。"""
import json
import time
from datetime import datetime

import ivp_common as C


def _aw(args, timeout=120):
    rc, out, err = C.sh(["aliyun"] + list(args), timeout=timeout)
    return out, err


def _json_tail(out):
    """aliyun CLI 输出可能带警告前缀，截取最后一个顶格 { 开始的 JSON。"""
    p = out.find("{")
    if p < 0:
        raise ValueError("no json: " + out[:200])
    return json.loads(out[p:], strict=False)


def run_instances(ecs, count, name_prefix, date_tag, nodes):
    ids = []
    for i in range(1, count + 1):
        name = "%s_%s_%03d" % (name_prefix, date_tag, i)
        hname = "%s-%s-%03d" % (name_prefix.replace("_", "-"), date_tag, i)
        out, err = _aw(["ecs", "RunInstances",
                        "--RegionId", ecs["region"], "--ZoneId", ecs["zone"],
                        "--ImageId", ecs["image"], "--InstanceType", ecs["instance_type"],
                        "--VSwitchId", ecs["vswitch"], "--SecurityGroupId", ecs["security_group"],
                        "--SystemDisk.Category", ecs.get("disk_category", "cloud_essd"),
                        "--SystemDisk.Size", str(ecs.get("disk_size", 200)),
                        "--InternetMaxBandwidthOut", str(ecs.get("bandwidth", 100)),
                        "--InternetChargeType", "PayByTraffic",
                        "--InstanceChargeType", "PostPaid", "--SpotStrategy", "SpotAsPriceGo", "--SpotDuration", "0",
                        "--Password", ecs["password"], "--Amount", "1",
                        "--HostName", hname, "--InstanceName", name])
        try:
            d = _json_tail(out)
            iid = d["InstanceIdSets"]["InstanceIdSet"][0]
        except Exception:
            raise RuntimeError("创建 ECS 失败: %s | %s" % (out[:300], err[:300]))
        ids.append(iid)
        nodes.append({"index": i, "name": name, "hostname": hname, "instance_id": iid,
                      "public_ip": "", "private_ip": ""})
        C.log("created", name, iid)

    for n in nodes:
        out, err = _aw(["ecs", "AllocatePublicIpAddress", "--RegionId", ecs["region"],
                        "--InstanceId", n["instance_id"]])
        if '"RequestId"' not in out:
            C.log("  alloc public ip:", n["instance_id"], (out + err).strip()[:120].replace("\n", " "))

    # 等待 Running
    for _ in range(50):
        st, _ = _aw(["ecs", "DescribeInstanceAttribute", "--RegionId", ecs["region"],
                     "--InstanceId", nodes[0]["instance_id"]])
        try:
            if _json_tail(st).get("Status") == "Running":
                break
        except Exception:
            pass
        time.sleep(12)
    time.sleep(20)

    ids_json = ",".join('"%s"' % x for x in ids)
    out, _ = _aw(["ecs", "DescribeInstances", "--RegionId", ecs["region"], "--InstanceIds", "[" + ids_json + "]"])
    d = _json_tail(out)
    by_id = {}
    for it in d.get("Instances", {}).get("Instance", []):
        by_id[it["InstanceId"]] = it
    for n in nodes:
        it = by_id.get(n["instance_id"], {})
        n["public_ip"] = ((it.get("PublicIpAddress") or {}).get("IpAddress") or [""])[0]
        n["private_ip"] = (((it.get("VpcAttributes") or {}).get("PrivateIpAddress") or {}).get("IpAddress") or [""])[0]
    for n in nodes:
        if not n["public_ip"] or not n["private_ip"]:
            raise RuntimeError("ECS 未拿到公网/内网 IP: %s" % n)
    return nodes


def release(ecs, nodes, keep=False):
    if keep:
        C.log("--keep-servers: 跳过释放（请手动执行 release）")
        return
    for n in nodes or []:
        iid = n.get("instance_id")
        if not iid:
            continue
        out, err = _aw(["ecs", "DeleteInstance", "--RegionId", ecs["region"],
                        "--InstanceId", iid, "--Force", "true"])
        ok = '"RequestId"' in out
        C.log("delete", iid, "ok" if ok else (out + err).strip()[:160].replace("\n", " "))
    time.sleep(6)
    out, _ = _aw(["ecs", "DescribeInstances", "--RegionId", ecs["region"], "--PageSize", "100"])
    try:
        d = _json_tail(out)
        remain = {it["InstanceId"] for it in (d.get("Instances") or {}).get("Instance", [])}
    except Exception:
        remain = set()
    for n in nodes or []:
        iid = n.get("instance_id")
        if iid:
            C.log("release check", iid, "GONE" if iid not in remain else "STILL_EXISTS")


def stage(task, cfg, state):
    ecs = dict(cfg["ecs"])
    ecs.update((task.get("ecs") or {}))
    date_tag = task.get("date_tag") or datetime.now().strftime("%Y%m%d")
    prefix = (task.get("ecs") or {}).get("name_prefix") or ("oi-verify-%s" % task.get("issue", "task"))
    count = int(ecs.get("count", 3))
    nodes = []
    run_instances(ecs, count, prefix, date_tag, nodes)
    for n in nodes:
        C.log("node%d %s pub=%s priv=%s" % (n["index"], n["name"], n["public_ip"], n["private_ip"]))
    return {"done": True, "facts": {"nodes": nodes, "ecs": {k: ecs[k] for k in
                                                            ("region", "zone", "image", "vswitch", "security_group",
                                                             "instance_type", "disk_size", "password") if k in ecs}}}
