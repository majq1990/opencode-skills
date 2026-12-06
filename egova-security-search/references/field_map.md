# 通用漏洞反馈字段映射

> `dws aitable field list --base-id qnYMoO1rWxDl1N54sz3zaKemW47Z3je9
> --table-id 5nfhyo15l28xmiwbncaml` 实测（18 字段）。fieldId 不会变；
> 表结构变更时重跑该命令校准。

Base：`qnYMoO1rWxDl1N54sz3zaKemW47Z3je9` / Table：`5nfhyo15l28xmiwbncaml`

| 字段名 | fieldId | 类型 | 写入策略 |
|---|---|---|---|
| 漏洞名称 | `4gwmb45gw59ydaf32cxe2` | text | 必填，如 `GeoServer SSRF(CVE-2024-29198)` |
| 涉及产品 | `hsbev78pozidp3chlbqbv` | text | 必填 |
| 影响版本 | `9o68ctopc44k71yux1sut` | text | 有就填 |
| 产品修复版本 | `j4zl5txwl9d6w4oesphqr` | text | 有就填 |
| 反馈日期 | `3qtmjhayi89ze1n7k539p` | text | `YYYY-MM-DD` |
| 反馈项目 | `73f2s179e3gk8j2srnlaw` | text | 工程项目名 |
| 涉及项目 | `c61uw94idfv3tt9zin1hv` | text | 有就填 |
| 项目更新方案 | `ifmptrr2lylhk6lnzq6xf` | text | 有就填 |
| 说明 | `u49zr78o7m8q75hojvu7i` | text | 必填，填方案文档 URL（先建文档后建记录） |
| 任务链接 | `t27p70i36kfrgkt08q5p2` | url | 需研发时填 Redmine issue URL（`{"link":..,"text":..}`） |
| 负责人 | `q6ililan3bdlalqbo1ynz` | text | 需研发时填研发负责人 |
| 状态 | `1i3xil8u8pp47a4fevazy` | singleSelect | 默认 `待整改`；选项：待整改/无需整改/项目自行整改 |
| 序号 | `c56vbq2xk3fd6gfg4miwq` | number | 必填，query 全表 max+1 |
| 修复时间 | `cqyxcxpvkvh19se586jw7` | date | 完结后回填 `YYYY-MM-DD` |
| 修复时间图片 | `d1w5l8pryx80aelgswnmt` | attachment | 留空（CLI 不支持附件直传） |
| 影响版本图片 | `qmzamfv9lbflfqylcn5go` | attachment | 留空 |
| 产品修复版本图片 | `5y7d2zggb3vq42knq12ij` | attachment | 留空 |
| 漏洞名称图片 | `3iiy5ued86h0wwjdr4fhj` | attachment | 留空 |

## 查询示例（判新/查重）

```bash
# 按漏洞名/CVE 查重（contain）
dws aitable record query --base-id qnYMoO1rWxDl1N54sz3zaKemW47Z3je9 \
  --table-id 5nfhyo15l28xmiwbncaml \
  --filters '{"operator":"and","operands":[{"operator":"contain","operands":["4gwmb45gw59ydaf32cxe2","CVE-2024-29198"]}]}' \
  --format json

# 取当前最大序号
dws aitable record query --base-id qnYMoO1rWxDl1N54sz3zaKemW47Z3je9 \
  --table-id 5nfhyo15l28xmiwbncaml \
  --sort '[{"fieldId":"c56vbq2xk3fd6gfg4miwq","direction":"desc"}]' --limit 1 --format json
```

## 写入 payload 示例

```json
{"records": [{"cells": {
  "4gwmb45gw59ydaf32cxe2": "GeoServer SSRF(CVE-2024-29198)",
  "hsbev78pozidp3chlbqbv": "geoserver、通途",
  "9o68ctopc44k71yux1sut": "2.26.3之前",
  "3qtmjhayi89ze1n7k539p": "2026-11-09",
  "73f2s179e3gk8j2srnlaw": "xx项目",
  "u49zr78o7m8q75hojvu7i": "https://alidocs.dingtalk.com/i/nodes/<方案文档nodeId>",
  "t27p70i36kfrgkt08q5p2": {"link": "https://faq.egova.com.cn:7787/issues/531001", "text": "支持 #531001"},
  "q6ililan3bdlalqbo1ynz": "张三",
  "1i3xil8u8pp47a4fevazy": "待整改",
  "c56vbq2xk3fd6gfg4miwq": 25
}}]}
```

singleSelect 传显示名（`待整改`），服务端做映射，拼错会被拒。
