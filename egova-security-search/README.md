# egova-security-search v1.1.0 接入说明（给钉钉 AI 助理）

## 包内容

| 文件 | 说明 |
|---|---|
| `SKILL.md` | 主技能（查→判新→登记→跟踪→通知，三个工作流） |
| `references/field_map.md` | 通用漏洞反馈 18 字段映射 + 查重/写入命令 |
| `references/redmine_auto_fix.md` | redmine-security-auto-fix 融合桥接（入口对照+调用约束） |
| `references/redmine_track.md` | Redmine 跟踪 + 群通知命令模板 |

## 接入方式（二选一）

1. **AI 助理后台添加 Skill**：把本 zip 上传（或把 `SKILL.md` 全文粘贴到 Skill 配置区，
   `references/` 三个文件作为附件/知识一并关联），触发词见 SKILL.md 头部。
2. **企业 skill 文件夹归档**：参考 redmine-security-auto-fix v2.10.0 的做法，
   上传到钉钉「企业skill」文件夹备查。

## AI 助理需具备的工具/权限

- 钉钉文档：搜索/读取（公告目录、方案目录）、创建文档（落方案目录需写权限）
- AI 表格：安全漏洞台账 Base（`qnYMoO1rWxDl1N54sz3zaKemW47Z3je9`）的读 + 通用漏洞反馈表写
- 群聊：向技术支持部-技术群发 @ 消息（发前须人工确认文案）
- Redmine：MCP `redmine_get_issue`（含 journals），无则配 API Key 走 REST

## 本地重型依赖（跑案件全链路才需要，在有 redmine-security-auto-fix 的机器上跑）

- `C:\Users\majq1\.skills-manager\skills\redmine-security-auto-fix\`（v2.12.0）
- `D:\git\redmine-assist` 仓 + `config.yaml` 密钥（不复制）
- Python 3.10+ 及 requests/pyyaml/python-docx/pandas/openpyxl/pdfplumber/bs4

## 触发词

安全搜索 / 查漏洞 / 漏洞公告 / 漏洞处理方案 / 新漏洞登记 / 漏洞跟踪 / egova-security-search
