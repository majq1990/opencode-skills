# Redmine 跟踪 + 群通知

## 1. 连接

- 现行地址 `https://faq.egova.com.cn:7787`（历史 `:7777` 链接查询时归一到此）。
- 自签证书，curl 加 `-k`；Key 取 Redmine 个人账户 → API 访问密钥，
  请求头 `X-Redmine-API-Key: <key>`。JSON 写操作必须 UTF-8 无 BOM，
  批转/改指派必须带 `notes`，否则 422。
- AI 助理本体若无 Redmine 工具：只输出跟踪结论 + 建单 checklist，
  交本地工程师执行；**禁止编造 issue 号**。

## 2. 跟踪（只读）

优先用 Redmine MCP（`redmine_get_issue`，`include` 含 journals/attachments/relations），
无 MCP 时用 REST：

```bash
curl -k -s -H "X-Redmine-API-Key: <key>" \
  "https://faq.egova.com.cn:7787/issues/<id>.json?include=journals" | python3 -m json.tool
```

看三点：`status.name`（是否已解决/已关闭）、`assigned_to`（研发负责人）、
`journals`（研发是否提交了修复说明/附件）。

## 3. 建单（无案件才用，本地工程师执行）

- 日常字段改动走 `egova-redmine-case-ops`（督办/转派/批量），本 skill 不重复造入口。
- 安全类建单最小字段：项目、标题（含 CVE/漏洞名）、指派人（研发负责人）、
  描述（含影响版本、复现/扫描证据、期望修复版本）。
- 建单成功后把 issue URL 回填通用漏洞反馈的 `任务链接` 字段：
  `dws aitable record update` 按 recordId 写 `t27p70i36kfrgkt08q5p2`。

## 4. 研发完结判定（满足任一即触发通知）

- issue 状态变为已解决/已关闭；或
- journals 出现研发提交的修复说明/补丁附件；或
- 用户明确说“研发已处理”。

## 5. 群通知（dws，一次发对）

目标：技术支持部-技术群 `cidgsiCJgzObLZ3s6dVcHHH8A==`；
@ 马健权 `DV7wiPCvGDNztXLtTbH6cyR0YyLATTZs8Z`、
李旺林 `DV7wiPCvGDNzsNhxDfaIppEiPAWEcARcv1Y`。

```bash
dws chat message send --group cidgsiCJgzObLZ3s6dVcHHH8A== \
  --at-open-dingtalk-ids "DV7wiPCvGDNztXLtTbH6cyR0YyLATTZs8Z,DV7wiPCvGDNzsNhxDfaIppEiPAWEcARcv1Y" \
  --content "<@DV7wiPCvGDNztXLtTbH6cyR0YyLATTZs8Z> <@DV7wiPCvGDNzsNhxDfaIppEiPAWEcARcv1Y> 【漏洞研发完结待催文档】<漏洞名>(<CVE>) 研发已处理（Redmine <issueURL>，处理人 <姓名>），请追着研发同事出修复文档，文档落到漏洞处理方案目录，台账记录 <recordId> 的说明字段回填文档链接。"
```

注意：`--at-open-dingtalk-ids` 与正文 `<@id>` 占位必须一一对应；
**PowerShell 下值必须加引号**，否则逗号被当数组分隔，@ 第二个人失效；
文案先报用户确认再发；发送返回 openTaskId 备查。
