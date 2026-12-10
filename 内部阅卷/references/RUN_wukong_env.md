# 悟空考核环境准备流程（通道⑥ 附录）

> 开考前用。阅卷口径见 `grading_rules_wukong.md`，阅卷操作见 `RUN_wukong.md`。
> ⚠️ 必读 `RUN_wukong.md` 第 0.5 节「环境准备避坑清单」——清库红线 + 8 项验收。

## 1. 采购（按量 or 包周）

| 项 | 值 |
|---|---|
| 地域/可用区 | cn-wulanchabu（cn-wulanchabu-b/c） |
| 镜像 | `m-0jlafwqq03tbtoerkiep`（悟空实操环境-2025年5月15日，60G） |
| 规格 | 8U32G：`ecs.g6.2xlarge`（可能停售）→ `ecs.u1-c1m4.2xlarge` 备选 |
| 系统盘 | cloud_essd 100G |
| 安全组 | `sg-0jliso7y75ht42qso0da`（开放 8080-22） |
| 交换机 | `vsw-0jlvkta1nuotmlm598ens` |
| 计费 | **按量付费**（考完+阅卷完释放）；或包周 |
| 网络 | 公网 100Mbps 按流量 |

```bash
env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY NO_PROXY="*" \
aliyun ecs DescribeAvailableResource --region cn-wulanchabu \
  --DestinationResource InstanceType --ZoneId cn-wulanchabu-b \
  --InstanceChargeType PostPaid --Cores 8 --Memory 32

env -u HTTP_PROXY ... aliyun ecs RunInstances --region cn-wulanchabu \
  --ImageId m-0jlafwqq03tbtoerkiep --InstanceType ecs.u1-c1m4.2xlarge \
  --SecurityGroupId sg-0jliso7y75ht42qso0da --VSwitchId vsw-0jlvkta1nuotmlm598ens \
  --InstanceChargeType PostPaid --InternetChargeType PayByTraffic \
  --InternetMaxBandwidthOut 100 --SystemDisk.Category cloud_essd --SystemDisk.Size 100 \
  --InstanceName "悟空考核-<日期>" --Password "eGovaZT@2023" --Amount 1
```
> 代理会掐断到阿里云/考核服务器的连接，所有命令带 `env -u HTTP_PROXY ... NO_PROXY="*"`。

## 2. 初始化（云助手）

```bash
# 2.1 拉起服务
SCRIPT='systemctl start dex wukong wuneng videocenter; sleep 20; systemctl is-active dex wukong wuneng videocenter mysqld'
aliyun ecs RunCommand --region cn-wulanchabu --InstanceId.1 <id> --Name start-svc \
  --Type RunShellScript --CommandContent "$SCRIPT" --Timeout 120
```
结果用 `aliyun ecs DescribeInvocationResults --region cn-wulanchabu --InvokeId <id>` 取，Output 是 base64。

```bash
# 2.2 写 license（两库都要写：wukong + data_exchange）
LIC=$(tr -d '\r\n' < <license文件>)
SCRIPT="mysql -uroot -p'eGovaZT@2023' wukong -e \"UPDATE com_license SET content='$LIC'\"
mysql -uroot -p'eGovaZT@2023' data_exchange -e \"UPDATE com_license SET content='$LIC'\"
systemctl restart dex wukong videocenter; sleep 25"
```
**机器标识**：本机 MAC 去冒号（`ip link show` 的 `link/ether xx:xx:...`）→ 如 `00163e13bfa8`。
新机 key 与镜像内置的不同（旧镜像 key 会报「无效授权，不包含对应的key」）。
生效验证：`curl http://<ip>:8080/wukong-api/free/license/info` 看 licenseKey 是否等于本机标识、validToDate 是否覆盖考核+阅卷日、功能码是否含 exam/wukong（应为 238 个左右）。

```bash
# 2.3 清脏数据 —— ⚠️ 见 RUN_wukong.md 0.5 节，只能删 creator<>'admin'
```
**清完必须验证 admin 模板数据还在**（COUNT ≈302 页 / ≈7 项目），否则模板会被删光。

## 3. 建考生账号

用 `scripts/wukong/` 同目录的账号生成器（改 PEOPLE 列表）：
- username = 拼音全名+工号；密码 eGova@123
- hash `a2defcd18070f91bc59c113ab499920309dbcbd7156faf3ef8b4086b986daced` + salt `GQQiaYnk`，encryptionType=Sm3WithSalt
- id 从 12001 起；租户 = `ca38aab2-23cd-4eca-93ed-1be55da90fb3`（大区）
- 必补：regionId=420000、userType=0、createTime、accountExpireTime、passwordExpireTime=NULL
- 角色 00003（工程，含大屏页面权限）→ com_role_member

**注意**：清理语句里 `DELETE FROM wukong_page_card` 这类要带库名前缀 `wukong.wukong_page_card`，否则报「No database selected」。

```bash
# 3.1 导 SQL（生成器输出 > file.sql）
SQL=$(cat accounts.sql)
aliyun ecs RunCommand --region cn-wulanchabu --InstanceId.1 <id> --Name import-accounts \
  --Type RunShellScript --CommandContent "mysql -uroot -p'eGovaZT@2023' --default-character-set=utf8mb4 wukong <<'SQLEOF'
$SQL
SQLEOF" --Timeout 120
```

## 4. 延期机制

- 单人延期：`UPDATE com_user SET accountExpireTime='<日期> 23:59:59' WHERE username='<账号>'`
- 全员延期：`UPDATE com_user SET accountExpireTime='<日期> 23:59:59' WHERE username<>'admin'`（**无条件**，加时间条件会漏掉本来就没到期的人）
- 群内确认用 `dws chat +send-to-group --group "<群名>" --text "..." --yes`
- 单聊用 `dws chat +dm --to "<姓名>" --content "..." --yes`

## 5. 收尾

```bash
# 5.1 批量改密（改过密码的才改回默认；密码永不过期那批不动）
mysql -uroot -p'...' wukong -e "UPDATE com_user SET password='<hash>', encryptionType='Sm3WithSalt', encryptSalt='GQQiaYnk', passwordExpireTime=NULL WHERE username<>'admin' AND password<>'<hash>'"
# 5.2 未作答名单（无页面且无项目）
mysql -uroot -p'...' wukong -e "SELECT a.name,a.username FROM com_user a WHERE a.username<>'admin' AND NOT EXISTS (SELECT 1 FROM wukong_page WHERE creator=a.username) AND NOT EXISTS (SELECT 1 FROM wukong_project WHERE creator=a.username)"
# 5.3 释放按量实例（不释放持续计费）
aliyun ecs StopInstance --region cn-wulanchabu --InstanceId <id>
aliyun ecs DeleteInstance --region cn-wulanchabu --InstanceId <id> --Force true
```

## 6. 阅卷表

- 模板目录（与阅卷表副本同目录）：`93NwLYZXWygl1kevsXK6m7w1JkyEqBQm`
- 复制模板：`dws drive +copy --node <模板nodeId> --folder <目录> --yes --format json`
- sheet 结构：主表 `st-f0fdfb04-5317`、马健权 `st-245b4f16-8174`、未作答 `st-d948ab5f-1622329`
- 改 sheet 名：`dws sheet update --node .. --sheet-id .. --name "考官N" --yes`
- 删多余 sheet：先 `dws sheet update --hidden false`（隐藏的删不掉），再 `dws sheet delete-sheet`
- 写表：`scripts/wukong/write_scores.py --sheet .. --col <扣分列> --rows rows.json`（36 行）
- AI 阅卷只需**一个考官 sheet**（全部考生同列组），不必维护多份
