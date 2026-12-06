# redmine-security-auto-fix 融合桥接（v2.12.0）

> 对方位置：`C:\Users\majq1\.skills-manager\skills\redmine-security-auto-fix\`
> （SKILL.md 40KB，29 个脚本；dist 有 2.1.0/2.12.0 发布包）。
> **本 skill 不复制它的任何逻辑，只做编排与补位**：查→判新→登记→跟踪→通知。
> 细节以对方 SKILL.md 为准，本文件只记本 skill 用到的入口。

## 能力 → 入口对照

| 本 skill 需求 | 对方入口 | 说明 |
|---|---|---|
| 台账查重（CVE跟踪表，第一优先） | `python scripts\vuln_ledger.py lookup "CVE-1,CVE-2"` / `recent --days 7` | base `qnYMoO1r...` 表 `S2LBsat`，只读，命中即免互联网搜索；CVE跟踪表字段见对方脚本内 `FIELD_IDS`。**注意只覆盖 2026 年管线 CVE，必须与通用漏洞反馈并查**（41 个 2017–2025 的 CVE 零重叠，见 `D:\opencode\file\2026-11-09\ledger_gap.json`） |
| 内部双链路检索（安全池+全库） | 单查：`python scripts\sec_kb_bridge.py "<查询词>" --top-cases 8 --top-docs 5`；案件全链路：`python scripts\process_issue.py <ISSUE_ID>` | 安全池走 demo 服务器 sec_kb（只读，失败自动降级全库）；密钥统一读 `D:\git\redmine-assist\config.yaml`，不得复制 |
| 案件附件解析→方案 | `process_issue.py`（report_parser 14类报告格式 + classify_vulns 工程/研发分流 + plan_builder 六章骨架 + 脱敏） | 0漏洞/解析失败有明确输出约定，不出空表冒充。**耗时预期**（实测）：中小案件约 10–45 分钟；大案（100+ 类，如 505980 162 类）约 2 小时。**一律后台执行**：启动后立即告诉用户"案件后台分析中，约 X 分钟后回来看"，给产物目录 `D:\opencode\_archive\<ID>\`（`<ID>_enriched.json` + `<ID>_fix_plan.md`，发布前须人工确认）；X 按附件规模估：附件 <5 个取 30 分钟，每多 5 个加 30 分钟，100+ 漏洞类直接报 2 小时 |
| 方案文档落到漏洞处理方案目录 | `process_issue.py <ID> --dingtalk-parent-node Gl6Pm2Db8D3moL97iZBDm5vyJxLq0Ee4` | 对方默认父目录是项目案例 `dQPGY...`，**本 skill 一律覆盖为漏洞处理方案目录**；发布后须回读校验再 `finalize_publication.py` 写回 |
| 新案件值守出草稿 | `python scripts\watch_new_cases.py --days 2 --limit 5` | 只产草稿，发布须人工确认（本 skill 工作流B同样：先审后发） |
| 次日滚动跟踪 | `python scripts\track_case_state.py --date <次日> --state <case_state.json> --progress <progress.json>` | progress 人工回填口头/钉钉进展 → 超期/进行中/待验证/已闭环四类 + 次日提醒 |
| 三源研判（CVE×扫描×资产，可选） | collect → `triage_cases.py` → `gen_security_report.py` 标准序列 | **已批准启用**（2026-11-09 马健权书面批准，阈值沿用初值）；后续改阈值仍需书面批准，只改 JSON 不碰代码 |
| 纯CVE无案件 | 走 `vuln-response`（`run_auto.py`/`llm_plan.py`抓取→研判→渲染→发布） | 对方 `collect_cve_intel.py` 即跨目录引用 vuln-response，本 skill 沿用该分工 |

## 对方明确不做的（本 skill 补位）

- **群机器人通知已移除**（发布即交付）→ 研发完结后 @马健权/李旺林的催文档通知由本 skill 工作流C发出。
- **只读台账、不写通用漏洞反馈** → 新漏洞登记（通用漏洞反馈 `5nfhyo15l28xmiwbncaml`）由本 skill 工作流B执行，字段映射见 `references/field_map.md`。
- 对方默认发布目录是项目案例 → 本 skill 一律用 `--dingtalk-parent-node` 指到漏洞处理方案目录。

## 调用约束（转述对方红线）

- Redmine 401/403/404 必须中断并明示，不得退化成"无附件"假方案。
- 请求前校验 URL 协议/IP，拒绝环回/链路本地/云元数据地址与 URL 内嵌凭据。
- 对外文案脱敏：私网/环回/链路本地 IP（含端口）→ `[内网地址已省略]`，凭据过红字帽；中文报告"密码："全角冒号。
- 代码类漏洞内部有方案时禁互联网检索；互联网查询词只含通用漏洞名/CVE/CWE/组件。
- internet 建议草稿（`web_search.py draft`）须人工审核后才 `apply_web_results.py` 合并。
