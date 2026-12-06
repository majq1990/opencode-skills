---
name: egova-security-search
description: 安全搜索Skill。查安全漏洞台账（通用漏洞反馈/软件漏洞/操作系统漏洞/CVE跟踪）、公司安全公告、漏洞处理方案三处知识库；工程查漏洞先走台账第一优先与redmine-security-auto-fix内部双链路，命中新漏洞时登记通用漏洞反馈并生成EGOVA处理方案文档（落漏洞处理方案目录）；需研发处理的用track_case_state次日滚动跟踪Redmine案件，研发完结后通知技术支持部-技术群并@马健权、李旺林催修复文档。触发词：安全搜索/查漏洞/漏洞公告/漏洞处理方案/新漏洞登记/漏洞跟踪/egova-security-search。
version: 1.1.0
---

# 安全搜索（egova-security-search）

融合 `redmine-security-auto-fix` v2.12.0
（`C:\Users\majq1\.skills-manager\skills\redmine-security-auto-fix\`）。
**本 skill 不复制它的逻辑，只做编排与补位**：查 → 判新 → 登记 → 跟踪 → 通知。
对方入口对照见 `references/redmine_auto_fix.md`，字段映射见 `references/field_map.md`，
Redmine 跟踪与通知模板见 `references/redmine_track.md`。

## 一、知识源定位（ID 不会变，直接用）

| 用途 | 类型 | ID |
|---|---|---|
| 安全漏洞台账（Base） | aitable base | `qnYMoO1rWxDl1N54sz3zaKemW47Z3je9` |
| CVE 跟踪（台账第一优先，查） | table | `S2LBsat`（查：`vuln_ledger.py lookup`，字段见对方脚本 `FIELD_IDS`） |
| 通用漏洞反馈（新漏洞登记表，写） | table | `5nfhyo15l28xmiwbncaml`（view `4rfxzkw7z8xiq13bb5axn`，字段见 field_map） |
| 软件漏洞表 | table | `oz3kcid3c79qy2lqspsn3` |
| 操作系统漏洞表 | table | `f3dzlj97k3121hq4adg10` |
| 三方依赖包漏洞表 | table | `xi7jwt0lfqjgjoe1mffx4` |
| 公司安全公告目录 | doc folder | `20eMKjyp81RNXGgjTnemL4wxWxAZB1Gv` |
| 漏洞处理方案目录 | doc folder | `Gl6Pm2Db8D3moL97iZBDm5vyJxLq0Ee4`（父目录即上行公告目录） |
| 技术支持部-技术群 | chat group | `cidgsiCJgzObLZ3s6dVcHHH8A==`（9 人，含马健权、李旺林） |

铁律：

- 所有 `dws` 命令加 `--format json`；写操作先出草稿等人确认，无预览能力的先报方案。
- `dws` 命令以 `--help` 为准，存在才用；不要编造 recordId/nodeId/option。
- 附件字段 CLI 不支持直传，一律留空。
- Redmine 现行地址 `https://faq.egova.com.cn:7787`；历史 `:7777` 链接查询时归一到 `:7787`。
- 密钥统一读 `D:\git\redmine-assist\config.yaml`，不得复制密钥到本 skill。

## 二、工作流 A：安全搜索（只读）

输入：CVE 编号 / 漏洞名 / 组件名 / Redmine issue 链接，四选一即可。

1. **台账第一**（照对方"建议优先级"第 0 位；**两表并查，缺一不可**——已实测：
   通用漏洞反馈 41 个 CVE（2017–2025 项目反馈）与 CVE跟踪表（2026 年自动化管线）
   零重叠，只查一表必漏）：
   - 有 CVE：`vuln_ledger.py lookup` 查 CVE跟踪表 **and** `dws aitable record query`
     按 `4gwmb45gw59ydaf32cxe2` 用 `contain` 查通用漏洞反馈（命令见 field_map）。
     任一命中且带修复文档/非待定状态 → 直接沿用，来源标记 `ledger`，跳过互联网搜索。
   - 无 CVE：通用漏洞反馈 `contain` 查漏洞名，再按需查软件/操作系统/三方依赖三表。
2. **内部双链路**（台账未命中才走）：`sec_kb_bridge.py "<查询词>"`（安全池优先）
   + 全库链路（由 `process_issue.py` 内 `recommendation_engine` 并行发起），结果按
   报告 → sec_pool → redmine_history → knowledge_base → internet 排序，代码类分流与
   互联网红线照对方规则。
3. **公告/方案文档**：`dws drive search --query "<关键词>"`（`dws doc search` 已标记
   deprecated，能用但优先 drive；团队空间内搜用 `dws wiki node search --workspace <id>`），
   命中后 `dws doc read --node-id <nodeId>` 读正文；
   方案目录（`Gl6P...`）优先，公告目录次之。
   已实测："漏洞处理方案"一搜即中方案目录 + `EGOVA-关于sudo漏洞处理方案`文档。
4. **Redmine**（有 key 才查）：`GET /issues/{id}.json?include=journals` 拿状态/指派/journals。
5. 输出对照表：台账命中（表名+状态+修复文档+关联案件）/ 内部链路命中 / 公告命中 /
   方案文档命中 / Redmine 状态；全无命中 → 明确说"新漏洞"，转工作流 B。

## 三、工作流 B：新漏洞登记（双无命中才进）

1. 先出草稿给人审：拟写入通用漏洞反馈的字段值 + 方案提纲，不直接写。
2. 人确认后两步落库（先文档后记录）：
   - 有 Redmine 案件：`process_issue.py <ID> --dingtalk-parent-node Gl6Pm2Db8D3moL97iZBDm5vyJxLq0Ee4`
    （附件解析→enrich→plan_builder 六章骨架→发布到漏洞处理方案目录→回读校验→
     `finalize_publication.py` 写回；命名 `EGOVA-关于 <软件> <漏洞名>(CVE-XXX)修复说明`，
     ≤60 字不含 `/`；明确不涉及的走简短版模板 B，定性句固定，灰区停下等人确认）。
     **耗时长，必须后台跑 + 先给预期**（见下表）：启动后台任务后立即回复用户
     "案件后台分析中，约 X 分钟后回来看结果"，并给出产物目录
     `D:\opencode\_archive\<ID>\`（`<ID>_enriched.json` + `<ID>_fix_plan.md`），
     不得让用户干等，也不静默跑完不吭声。
   - 纯 CVE 无案件：走 `vuln-response`（`run_auto.py` 抓取→研判→渲染→发布→回写台账）。
   - 写通用漏洞反馈记录：`dws aitable record create`（`cells` 格式，见 field_map）；
     序号=max+1，状态默认 `待整改`，说明字段填方案文档 URL，`任务链接` 填 Redmine issue URL。
   - 方案只写现场实际采用的路线：备选路线（如更高版本、换容器等未走的方案）不得写入对外文档。
3. 回报：文档链接 + 记录 ID。如需研发介入，转工作流 C。

## 四、工作流 C：研发跟踪 + 群通知

1. 登记时若判定需研发处理：记录 `任务链接` 填 Redmine issue URL，状态保持 `待整改`，
   负责人填研发负责人。已有案件只跟踪不建单；无案件需建单时输出建单 checklist
   交工程师执行（见 redmine_track），不要编造 issue 号。
2. 跟踪：`track_case_state.py --date <次日> --state <case_state.json> --progress <progress.json>`
   次日滚动（progress 人工回填口头/钉钉进展），叠加 `GET /issues/{id}.json?include=journals`
   看状态。状态变已解决/已关闭、或 journals 出现研发修复说明、或用户明确说研发已处理，
   即视为"研发处理后"。
3. 通知（研发处理后立即执行，对方已移除群通知，由本 skill 补）：

```bash
dws chat message send --group cidgsiCJgzObLZ3s6dVcHHH8A== \
  --at-open-dingtalk-ids "DV7wiPCvGDNztXLtTbH6cyR0YyLATTZs8Z,DV7wiPCvGDNzsNhxDfaIppEiPAWEcARcv1Y" \
  --content "<@DV7wiPCvGDNztXLtTbH6cyR0YyLATTZs8Z> <@DV7wiPCvGDNzsNhxDfaIppEiPAWEcARcv1Y> 【漏洞研发完结待催文档】<漏洞名>(<CVE>) 研发已处理（Redmine <issueURL>），请追着研发同事出修复文档，文档落到漏洞处理方案目录，台账记录 <recordId> 的说明字段回填文档链接。"
```

`--at-open-dingtalk-ids` 与正文 `<@...>` 占位必须一一对应；文案先报用户确认再发。
**PowerShell 坑**：该参数值必须加引号，不加引号逗号会被当数组分隔，两个 ID 会被
拼成一个带空格的字符串，@ 第二个人失效（已用 `--dry-run` 验证）。

## 五、边界

- 不做批量删表/删记录/删文档；不改历史记录状态（只追加跟踪备注）。
- 灰区组件不判不涉及；CVSS 以厂商/NVD 实查为准，不编版本号、命令、链接，缺的写"待人工确认"。
- 三源研判链路已批准启用（2026-11-09，马健权书面批准，阈值沿用初值；`triage_rules.json` 的 `approved_by` 已更新）。后续阈值调整仍需责任人书面批准。
- 对外文案脱敏：私网/环回/链路本地 IP（含端口）→ `[内网地址已省略]`，凭据过红字帽。
