---
name: oneinstall-verify-pipeline
description: 一键部署（oneinstall_v2）配置调整后的端到端验证流水线：代码合入 main → Jenkins oneinstall_v2_test 测试打包（不勾 RELEASE）→ 校验 code_test 包 → 买 3 台阿里云 ECS（Kylin V10 SP3 x86）→ dl_v2_dev.sh（dev 通道）下载 → init/render/step0-3 全量部署 → 验收与 env/运行态断言 → 生成验证截图 → Redmine 写评论+附件并批回测试 → 释放服务器。当用户说「按案件落地修改后走验证」「一键部署调整验证」「跑一遍验证流水线」「打个测试包并买服务器验证（dev 包）」「验证结果截图挂案件并批回」「oneinstall verify pipeline」时使用。
---

# oneinstall-verify-pipeline

把「一键部署调整 → 打包 → 买机验证 → 回写案件」的流程固化为可续跑流水线。

脚本目录：`D:\git\opencode-skills\oneinstall-verify-pipeline\scripts\`（`pipeline.py` 为入口）
默认配置：`D:\opencode\config\oneinstall-verify.json`（可用环境变量 `IVP_CONFIG` 覆盖）

## 前置条件

1. 调整代码已提交并合入 `main` 且已推到 GitLab（流水线**不做**代码修改与 git 推送）。
   - GitLab `10.255.30.1:222/8000` 本机偶发不可达时，用 `git bundle` 经 demo 服务器中转 push。
2. 本机具备：`aliyun` CLI（已配置 AK）、`curl.exe`、`python`（paramiko + Pillow）、`~/.ssh/id_rsa.pub`；可访问 Jenkins（onekey 8099）与 oneops（8093）。
3. 已确认本次是**测试包**（RELEASE 不勾选，不发布正式包）。

## 任务文件（task.json）

在工作目录（`D:\opencode\file\<日期>\oneinstall_verify_<issue>\task.json`）写好任务描述，参考 `examples/task_538637_xuanzang.json`：

| 字段 | 说明 |
|---|---|
| `issue` / `title` / `workdir` / `date_tag` | Redmine 案件号、标题、工作目录、ECS 命名日期标签 |
| `jenkins.expect_commit` | 期望 main 提交短哈希（校验 checkout 是否包含本次合入） |
| `jenkins.code_asserts` | 对 `code_test` 包内文件的断言：`[{"file": "oneinstall_v2/...", "contains": [...], "not_contains": [...]}]` |
| `ecs.name_prefix` | ECS 名称前缀（默认 `oi-verify-<issue>`） |
| `checks.service` | 待验证的微服务名（如 `xuanzang`） |
| `checks.env_must_not_contain` | 生成的 `<svc>.env` 中**不得出现**的字符串（每项计数须 0） |
| `checks.env_must_match` | 必须匹配的正则（如 `TD_URL=[0-9.]+:[0-9]+/trace`） |
| `checks.acceptance_grep` | 从验收日志里抓取展示的行关键字 |
| `checks.before_lines` | 修复前配置（用于截图「修复前 vs 修复后」对照，可空） |
| `checks.extra_checks` | 其他节点文件对照检查：`[{"host":"node3","file":"...","must_contain":["正则/字符串"],"label":"..."}]` |
| `redmine.status_id` / `assigned_to_id` | 批回状态（18=测试中）与测试人员 id（赵欣=737） |
| `redmine.commit_lines` / `change_lines` / `notes_tail` | 评论里记录的提交信息、改动点、结尾语 |
| `notify.open_ids` / `tail` | 钉钉私信接收人 openDingTalkId 列表与结尾语（可选） |

## 运行

> 全流程耗时约 **3.5~4.5 小时**（下载 26G 约 2~2.5h + 部署 ~1h）。**必须放到后台**执行（`background: true` 或 `nohup`），并周期性查看 `state.json` / 日志，不要在前台死等。

```powershell
# 全流程（默认 finally 自动释放 ECS；异常中断后重跑会从已完成阶段续跑）
python D:\git\opencode-skills\oneinstall-verify-pipeline\scripts\pipeline.py run --task <task.json>

# 只跑到某阶段 / 从某阶段续跑（调试验证用 --keep-servers 保留机器）
python pipeline.py run --task task.json --to verify --keep-servers
python pipeline.py run --task task.json --from deploy

# 状态 / 手动释放
python pipeline.py status --task task.json
python pipeline.py release --task task.json
```

阶段：`jenkins → ecs → dl → init → deploy → verify → report → release`

- `verify` 返回 `all_pass=false` 时流水线会停下（不会自动回写案件）；可 `--allow-verify-fail` 强制继续，或修正后再 `--from verify`。
- 建议在开跑时额外用 automation 设一个当日 23:30 的兜底释放任务（调用 `release_nodes.py` 式脚本或 `pipeline.py release`），验证完手动删除（`finally` 正常也会释放）。
- 每阶段结果写入 `<workdir>\state.json`（`facts.jenkins` / `facts.nodes` / `facts.verify` 等），日志实时打印。

## 各阶段做了什么

1. **jenkins**：`POST /job/oneinstall_v2_test/buildWithParameters?RELEASE=false`（201）→ 用 queue item 的 `Location` 追踪构建号（无 Location 时按 commit 兜底找 console）→ 等构建结束 → 校验 `Checking out Revision <expect_commit>`、SUCCESS、跳过正式包 → 从 oneops 下载 `code_test/oneinstall_v2-code_latest.tar.gz` 并校验 `.VERSION` 与 `code_asserts`。
2. **ecs**：`aliyun ecs RunInstances` 买 `count` 台抢占式（默认 3 台 `cn-wulanchabu-c`，Kylin V10 SP3 x86 镜像，200G 系统盘）；`AllocatePublicIpAddress` + DescribeInstances 取公网/内网 IP。
3. **dl**：节点初始化（hostname、/etc/hosts、本机公钥 + node1 公钥分发、known_hosts、node1→其余节点 mesh 自检、下载 `dl_v2_dev.sh`）→ 按任务输入运行 `dl_v2_dev.sh`（OS 菜单 `[3,1,1]` Kylin→V10SP3→x86；base=2；script=2 麒舰平台微服务；确认空行；账号/密码；`0` 全选 web）→ 轮询至下载进程退出且包数 ≥ 30（curl 日志无「下载失败」）。
4. **init**：`head -n -1 oneinstall_v2.sh > oneinstall_v2_init.sh; bash oneinstall_v2_init.sh < /dev/null`（解压约 6 分钟）→ 上传并执行 `render.sh`（hosts.yml 三节点 IP、eurbanpro_multi_server.yml 各组件节点编排、all.yml 的 `egova_license_url` 和 `outlet_nginx_ip`）。
5. **deploy**：step0（`0` + 端口 7777）→ step1（`1` 装 ansible/ntp/jdk）→ step2（`2→0→IP` 加节点）→ 基础软件预装（`echo y | i_software.sh <type> <host>`，默认 9 项，校验日志无 `failed=1`）→ step3（`3→2→1` + 40 个 `y` 后台部署）→ 监控 `deploy.latest.log` 直到部署进程退出（约 1h，出现 `failed=[1-9]` 会记录）。
6. **verify**：解析最新 acceptance 日志（`结果: PASS=x WARN=y FAIL=z` + 服务 PASS 行）；从 metadata 定位服务 IP/端口/base_path → 到对应节点检查 `<svc>.env` 断言（must_not_contain 计数 / must_match 正则 / 关键行）；`systemctl is-active`、`ss -lntp | grep :port`、入口 URL HTTP 码；执行 `extra_checks`；用 Pillow 生成 2 张终端风格截图（`<issue>_verify_<svc>_env.png`、`<issue>_verify_acceptance.png`）到 `<workdir>\evidence\`。
7. **report**：上传截图到 Redmine（`POST /uploads.json`）→ `PUT /issues/<id>.json` 带 `notes`、`status_id`、`assigned_to_id`、`uploads`（注意字段是 **uploads** 不是 attachments）→ 重新 GET 校验并写 state → 钉钉私信 `notify.open_ids`（经 dws）。
8. **release**：`DeleteInstance --Force true` 并确认 GONE（`finally` 默认也会执行；`--keep-servers` 跳过）。

## 实测踩坑（脚本已规避，手改时注意）

- **Redmine 上传附件**：Python `urllib` POST 会被 WAF 403；必须用 `curl.exe -k --data-binary @png`。`PUT /issues/:id.json` 关联附件字段是 `issue.uploads`（`attachments` 返回 200 但不关联）。`/issue_statuses.json`、`/users/current.json` 被 WAF 403 属正常，不要依赖。
- **Jenkins**：队列位置要看 POST 响应 `Location` header；构建号不要猜 `nextBuildNumber+1`（可能有别的会话同时构建）。Python urllib 访问 Jenkins/oneops 可能被 403，脚本统一 curl。
- **ECS**：`AllocatePublicIpAddress` 在实例刚创建时可能报 `IncorrectInstanceStatus`，重试/DescribeInstances 即可；释放要 `--Force true`。
- **节点 SSH**：本机 `ssh root@<ECS公网IP>` 可能挂起（不认本机密钥），全程用 paramiko（首次密码 `Egova@123`，setup 后密钥）。
- **节点内网 IP**：每次采购私网 IP 不同，render 必须用 `state.facts.nodes` 的实际 IP，不能写死。
- 预装基础软件后 metadata 还没有 microservice 条目，**不需要**手工 fill depends——step3 的 i_common_software 会自动 `update_depend_key`。
- `dl_v2_dev.sh` 启动要用 `setsid nohup ... < /root/dl_input.txt > /logs 2>&1 &`（写成 start_dl.sh 上传执行，避免 ssh 通道读阻塞）；下载日志含进度百分比，等 `running=0` 再断言包数。
- 本机 `aliyun` CLI 输出可能带告警前缀，解析 JSON 时取第一个 `{` 开始并 `strict=False`。
- 所有中文长文本经「UTF-8 文件 + Python subprocess 直调 node.exe dws.js」，不要经 PowerShell 变量传参。

## 结果交付

`pipeline.py status --task task.json` 查看阶段与关键 facts；完成后向用户汇报：
- 提交（fix commit / merge main commit）、Jenkins 构建号与测试包 VERSION
- 验收 PASS/WARN/FAIL、env 断言结果、运行态（active/端口/入口 HTTP）
- 案件回写结果（状态、指派人、附件名）与已释放 ECS 列表
