---
name: qijian-deploy
version: 1.2.0
description: 麒舰（eurbanpro）微服务栈一键自动化部署技能。从阿里云 ECS 抢占式采购（cn-beijing-h / ecs.e-c1m4.2xlarge）到 oneinstall_v2 install.sh 菜单 0/1/2/3 全流程自动化，支持银河麒麟 V10 SP2/SP3/V11、openEuler 22.03/24.03、UOS 20-1060a/1060e/1070a、CentOS 7.9 等多种 OS（x86 与 aarch64），根据用户指定的操作系统自动选择镜像 ID 与 dl_v2.sh 菜单路径；节点分布支持 2/3/5 节点预设加动态规划。用户说"部署一套麒舰"、"采购麒舰部署机"、"跑一遍 oneinstall_v2"、"麒舰考核环境准备"、"部署麒舰 kylin V10 SP3"、"用欧拉 22.03 跑麒舰"、"/qijian-deploy" 等任一表述时必须激活本技能。部署异常自动推送钉钉 #oneinstall 告警，成功后在对话回显摘要。
---

# 麒舰微服务栈一键部署 Skill

> **版本**：v1.5.7（2026-11-19：无人值守加固——install 步骤异步轮询 / Tomcat -security 修复 / 渲染容错 / 镜像清单刷新；补 pitfall 38-42）
> 　v1.5.6（2026-11-18：新增 `scripts/acc_verify.sh` 权威验收；补 pitfall 31-35：nacos namespaceId / NETTY_PORT / list-units 单元名 / CRLF / 验收脚本误报）
> **最近一次成功部署**：2026-11-10（乌兰察布 C 区，麒麟 V10 SP3 x86，3 节点 8U32G；入口 `/eurbanpro/index.html` HTTP 200）
> **注意**：本 skill 用于麒舰考核/测试环境快速搭建。生产环境部署走独立流程。

> ℹ️ **默认行为：完整流程**
> 本 skill 的标准动作是**全流程跑完**：采购 → 下载 → 解压 → 本地源/ansible → 配置渲染 → 应用部署 → 验收（入口 HTTP 200）→ 版本探测。
>
> **唯一的例外记录（2026-11-12）**：因 `oneinstall_v2` 一键功能本身待改，用户要求本轮**只做到脚本解压**，
> 部署工作临时移交《oneinstall_v2 一键功能修改评估》会话。这是**一次性安排**，不是 skill 的默认边界。
> 后续正常调用本 skill，仍按第六~九章把部署跑完。

## 目的

从零采购阿里云 ECS 开始，自动完成麒舰（eurbanpro）微服务栈分布式部署。全程在本地 Windows 环境执行（aliyun-cli 本地调用，SSH 直连 ECS 节点），不经过跳板机。

## 工具依赖检查

| 工具 | 用途 | 检查命令 | 安装方式 |
|---|---|---|---|
| aliyun-cli | 阿里云 API 调用 | `aliyun configure list` | `winget install Alibaba.Chinese.A AlibabaCloudCLI` |
| jq | JSON 解析 | `jq --version` | `winget install jqlang.jq` |
| yq | install.sh 菜单/配置读写（**主控机必需，缺了菜单都起不来**） | `yq --version` | GitHub `mikefarah/yq` releases 下 `yq_linux_amd64` 放 `src/bin/yq`（官方查找路径）或系统 PATH；yum/apt 无此包 |
| sshpass | 密码方式 SSH 免密分发（Git Bash 下不可用，用 python paramiko 替代） | `sshpass -V` | MSYS2: `pacman -S sshpass`；或 paramiko |
| ssh / scp | 远程连接与文件传输 | `ssh -V` | Windows 11 自带 |
| tar | 打包 oneinstall_v2 源码 | `tar --version` | 自带 |
| curl | 钉钉推送 | `curl --version` | 自带 |

## 触发方式

- 显式 slash：`/qijian-deploy`
- 自然语言："部署一套麒舰"、"采购麒舰部署机"、"跑一遍 oneinstall_v2"、"麒舰考核环境准备"等

## 输入约定

| 参数 | 默认 | 覆盖示例 |
|---|---|---|
| OS 版本 | `kylin_v10_sp3_x86` | "部署麒舰 用 openEuler 22.03 x86" |
| 节点数 | 3 台 | "2 节点精简部署" |
| region | `cn-beijing` | "用乌兰察布 h 区" |
| 实例规格 | `ecs.e-c1m4.2xlarge` (8U32G) | "用 16U64G" |
| 付费模式 | 抢占式（SpotAsPriceGo） | "改按量付费" |
| 麒舰版本 | `release720` | "装 release730" |
| 项目代号 | `faq` | "项目用 demo" |

## OS → 镜像 → 下载包 联动

所有映射固化在 `config/os_image_map.yml`。

**阶段 0 必须执行**：
1. 从用户输入解析 OS 名称，在 `os_image_map.yml` 的 `aliases` 里匹配到 OS key
2. 根据 region 从 OS 的 `images` 取 ImageId
3. 取出 OS 的 `dl_v2_menu`（3 个整数）+ `dl_v2_input_template`（通用部分），在阶段 3 拼成完整 10 行输入
4. 若 OS 条目 `verified: false`，**必须先 ssh node1 手工跑一次 `dl_v2.sh` 核对菜单路径**，确认后回写 `os_image_map.yml` 并把 `verified` 改为 `true`

> ⚠️ 错一行菜单会导致下错包，后续阶段 4 才爆掉，浪费 40+ 分钟。

## 关键常量

| 项目 | 值 |
|---|---|
| 执行环境 | 本地 Windows 11（Git Bash），aliyun-cli + SSH 直连 ECS |
| 阿里云区域 / 可用区 | cn-beijing / cn-beijing-h（乌兰察布备选：cn-wulanchabu / cn-wulanchabu-c，VPC vpc-0jl32yi9rx5ovum932wnz，vsw-0jlfj7todyuefm058cws1）|
| VPC / 交换机 | vpc-2ze5yg4iioqg6p8be1abs / vsw-2ze6dmyu5gjp9p9oes7qa |
| 实例规格 | ecs.e-c1m4.2xlarge (8U32G) |
| 付费模式 | SpotAsPriceGo 抢占式 |
| 节点数量 | 默认 3（可变） |
| 系统盘 | 80G cloud_essd（**采购规范 2026-11-06：不挂数据盘，容量需求直接扩系统盘**）|
| 安全组 | sg-2ze1pookadxppb0kx9q2（同 VPC，ALL -1/-1 src=10.0.0.0/8）|
| root 密码 | 不写死：`ROOT_PASS` 环境变量或 `ROOT_PASS_FILE`（默认 `~/.qijian/root_pass`，600）；都缺失时 `auto_deploy.sh` 直接 exit 2 |
| SSH 密钥 | 本地 `~/.ssh/id_rsa`（阶段 2 分发到 ECS 节点）|
| oneinstall_v2 源 | 本地 `D:\git\oneinstall_v2` |
| 麒舰版本 | release720 |
| 项目代号 | faq |
| 包下载账号 | 用户名 `DL_USER`（默认 majianquan）；口令 `DL_PASS` 或 `DL_PASS_FILE`（默认 `~/.qijian/dl_pass`），未配置时沿用 ROOT_PASS |
| License 服务 | 乌兰察布统一 `172.21.133.146:11113`（填 `egova_license_url`，无 http:// 前缀）|

> ⚠️ **凭据（D15）**：`auto_deploy.sh` 已不再硬编码 root 口令 / webhook token。
> 钉钉推送走 `DINGTALK_WEBHOOK` 或 `DINGTALK_WEBHOOK_FILE`（默认 `~/.qijian/dingtalk_webhook`），
> 未配置时只打印「未配置 webhook，跳过推送」并继续部署。
> **历史上已泄露的口令与 token 必须立即轮换**（钉钉机器人后台重置 access_token + 服务器改密），改代码不能替代轮换。

## SSH 密钥说明

- 本机密钥：`~/.ssh/id_rsa`（RSA）或 `~/.ssh/mjqegova-ed25519`（ed25519，较新部署用）
- 阶段 2 通过 sshpass 将本地公钥分发到 ECS 节点
- qijian 集群内节点间 SSH 走内网，同 VPC SG 内互通无需额外配置

## 全自动模式（推荐，2026-11-06 实战固化）

`scripts/auto_deploy.sh` 覆盖「采购 → 公共访问 → 拉包 → 渲染配置 → install.sh 0→1→2→3 → 验收」全流程，无人值守，失败自动推钉钉：

```bash
cd ~/.agents/skills/qijian-deploy/scripts
export ROOT_PASS='<从密钥管理取>'      # 或写入 ~/.qijian/root_pass（600）
export DINGTALK_WEBHOOK='<钉钉机器人 webhook>'   # 可选；或写入 ~/.qijian/dingtalk_webhook
bash auto_deploy.sh                        # 默认：乌兰察布 C 区 / 系统盘 200G / 3 节点 / faq
bash auto_deploy.sh --region cn-beijing --zone cn-beijing-h   # 换北京
bash auto_deploy.sh --disk 100 --nodes 3                       # 改系统盘大小
bash auto_deploy.sh --instance-name qijian-1202                # 指定实例名（chain.py 会传）
```

> 编排器（security-ops-chain）调用时由 `chain.py` 注入 `RUN_ID/RUN_DIR/WORKDIR`（并继承
> 操作者环境里的 `ROOT_PASS`）、传 `--instance-name`；`RUN_DIR/acceptance_skill.log`
> 是 A0 验收门的读取路径（脚本同时 cp 一份到 WORKDIR 兼容旧流程）。

内置能力（今天踩过的坑全部自动处理）：
- 采购只传 `--SystemDisk`（**规范：不挂数据盘**，容量靠系统盘扩容）
- 公钥分发 + node1→其余节点内网免密自检
- 服务器端 `setup_node1.sh`：解压 oneinstall → GitHub 拉 yq 双落位（src/bin + PATH）→ `mkdir /etc/systemd/system.conf.d` → 后台 dl_v2（正确菜单序列 `3/1/1/2/2/空/账号/密码/项目/0`；**第 4 位 base_select 必须是 2**，第 3 位是架构 1=x86）
- 等待拉包完成（≥27 包断言）
- `render.sh`（服务器端 yq）：hosts.yml 三私网 IP、`eurbanpro_multi_server.yml` 按 3-node-standard 预填 master、`all.yml` 写 `outlet_nginx_ip=P1` 与 **固定 license `172.21.133.146:11113`**、metadata 段 null→`{}`（outlet_nginx NoneType 坑）
- install.sh 四步后台化（输入文件 + rc 轮询 + 超时），step3 序列含灵珑 y
- 验收：优先跑 **`scripts/acc_verify.sh`**（skill 侧权威实现，三项：入口可达 / 端口一致性 / nacos 注册带 namespaceId），产出 PASS/WARN/FAIL 计数
  远程用法：`python scripts/rrun.py put <n1_ip> scripts/acc_verify.sh /root/acc_verify.sh` → `python scripts/rrun.py exec <n1_ip> --cmd 'sed -i "s/\r$//" /root/acc_verify.sh; bash /root/acc_verify.sh'`
  只有 `FAIL=0` 才算验收通过；WARN 逐条判「是否预期」（如无前端入口的服务本就无 login_url）
- 失败态：非 0 退出时若 RUN_DIR 存在且无 `chain_state.json`，补写 `state=已部署-失败`（不覆盖 chain.py 写的状态）
- 部署后闭环 K 段有**段内验收门**：`ACCLINE` 不含 `FAIL=0` 时打印「验收 FAIL>0 或缺失，跳过 K1-K5」，不执行 K1-K5，但退出码语义不变（末尾 `true`）
- K 段先生成 `RUN_DIR/manifest.tsv`（package_file/member/size/sha256，`tar -tzf` 成员级；失败降级 member=`*` 并 WARN，不阻塞）
- 产物：`D:\opencode\file\<当天>\auto-deploy.log`、`instances.txt`、`SUMMARY.md`、`runs/<RUN_ID>/{acceptance_skill.log,manifest.tsv,provenance.json,deploy_record.md}`

#### 应用部署（install 3）的全自动通道（2026-11-08 实战定型）

**install 3 的依赖配置交互是工具设计内的人工决策环节**（55 个微服务 × 各自依赖清单），静态输入序列写不全（实测 4 轮失败）。定型方案 = 三阶段压缩：

1. **CLI 预装支持软件**：工具箱自带跳菜单入口 `echo y | ./i_software.sh <type> <host_name>`（在 `shell/tools/` 下；host 传 hosts.yml 主机名 node1/2/3；唯一交互=show_params 的 `y`）。按渲染分配装：mysql@P1、redis@P1+@P3、nacos@P1、TDengine@P1、TDengine3@P2、zookeeper@P3、kafka@P3、postgresql@P1。**外层 RC 不可信**（工具箱不传 ansible 失败码），判定看 `f4_<type>_<host>.log` 的 `failed=1` 与 metadata 实例。
2. **yq 预填依赖**：装完后动态读 metadata 实例 key（`yq '.mysql | keys | .[0]'` 等），给每个微服务 `.microservice.<app>.<app>_N.depends[i].depend_key` 预填——把逐项人工选实例压成脚本写入。type→实例映射：mysql→mysql_1、redis→node1 实例、usercenter_redis→node3 redis 实例、其余同名单实例；microservice 类型依赖指 `<sub_type>_1`。
3. **y 冗余触发**：依赖预填后所有决策点 y 可答，`printf '3\n2\n1\n'` + 40 个 `y\n`（2 秒间隔）触发部署。

**包缺口侦破法**（dl_v2 清单之外的包）：oneops 源站 nginx 开目录浏览，`curl --header "$AUTH" http://oneops.egova.com.cn:8093/one/v2/` 逐层 `grep href`。已知特殊位置：
- lua-resty-egova.tar.gz → `/one/v2/tools-script/oneinstall_v2/src/bin/tools/`（nacos playbook 硬依赖，缺失时 nacos failed=1）
- env-common-bin-x86 → `/one/v2/` 根目录（无 kylinV10_x86 前缀）
- **zookeeper/kafka 主 tgz 在全部 ini 与源站目录均不存在**（2026-11-08 实测）——周五部署的来源待查，遇到缺失先找项目经理确认内网源位置

依赖：`aliyun-cli`、`python` + `paramiko`（Windows 无 sshpass）、本地 `~/.ssh/id_rsa`、`D:\git\oneinstall_v2`。

> 已知边界：`install.sh step2（加服务器）`自动喂 `2\nq`（hosts 已预填 + 免密已配时等价跳过）；若上游改版导致交互变化，看 `/egova/install_step<N>.log` 修正输入序列。

---

## 全流程

### 阶段 1：采购 ECS

> ⚠️ **采购节奏（用户明确规则，2026-11-24 固化，违反即视为流程错误）**
>
> **先只买 1 台（node1）→ 等 `dl_v2` 全部下载完成 → 再买其余 2 台 → 继续后续阶段。**
>
> 理由：下载阶段耗时 1-2 小时且是最容易失败的环节（404 / 坏包 / 磁盘不足 / 菜单错位），
> 提前把 3 台都开起来既烧钱又掩盖问题；先开 node1 还能顺带验证镜像（wget / 分区 / 密码 / 菜单位），
> 把镜像类缺陷挡在最便宜的时刻。**不要用 `--Amount 3` 一次开满。**

```bash
aliyun ecs RunInstances \
  --RegionId cn-beijing --ZoneId cn-beijing-h \
  --ImageId <从 os_image_map.yml 选定> \
  --InstanceType ecs.e-c1m4.2xlarge \
  --VSwitchId vsw-2ze6dmyu5gjp9p9oes7qa \
  --SecurityGroupId sg-2ze1pookadxppb0kx9q2 \
  --SystemDisk.Category cloud_essd --SystemDisk.Size 80 \
  --InternetMaxBandwidthOut 100 --InternetChargeType PayByTraffic \
  --InstanceChargeType PostPaid --SpotStrategy SpotAsPriceGo --SpotDuration 0 \
  --Password "$ROOT_PASS" --Amount 1 \
  --HostName qijian-node1 --InstanceName qijian-deploy-n1
```

> ⚠️ aliyun-cli `RunInstances` 必须加 `--RegionId`（否则静默失败）；spot 实例公网 IP 必须主动调 `AllocatePublicIpAddress` 获取。
> 详见 memory `feedback_aliyun_cli_quirks.md`。

轮询 `DescribeInstanceAttribute` 直到 Status=Running，获取公网 IP。

### 阶段 2：密钥分发 + 基础连通

```bash
sshpass -p "$ROOT_PASS" ssh-copy-id -o StrictHostKeyChecking=no root@<公网IP>
```

验证：`ssh root@<公网IP> 'uname -a; cat /etc/os-release | head -3'`

sshpass 不可用时替代方案：
- 方案 A：ECS 创建时指定 `--KeyPairName`（需提前在阿里云创建密钥对）
- 方案 B：手动 `ssh-copy-id root@<IP>`（Claude 提示用户输入密码）

### 阶段 3：下发 oneinstall_v2 + 下载资源包

1. 本地 `D:\git\oneinstall_v2` 打 tar → scp 到 node1 → 解压到 `/egova/onekey_install/oneinstall_v2`
2. 在 node1 跑 `bash dl_v2.sh`（官方下载脚本，断点续传），喂 10 行输入（2026-11-08 源码级确认的菜单顺序）：
   ```
   3                  # ① OS 家族：3=银河麒麟
   1                  # ② 版本（1=V14 智信云标准）
   1                  # ③ CPU 架构：1=x86 / 2=arm  ⚠️ 麒舰 x86 选 1
   2                  # ④ base_select —— ⚠️ 必须选 2！
   2                  # ⑤ script_select：INSTALL_FILE_ARRAY[1]=ms-eurbanpro（麒舰微服务清单）
                      # 空行 = web_ver 默认 release720
   majianquan         # ⑥ account
   $DL_PASS           # ⑦ password（DL_PASS，未配置时沿用 ROOT_PASS）
   faq                # ⑧ project
   0                  # ⑨ web_app_select（全选）
   ```

> ⚠️ **参数位血泪教训（2026-11-08 两次踩坑）**：
> ① 菜单顺序是 OS→版本→**架构**→base→script（源码 display_os_version→CPU 架构→display_base_type），
> 架构位和 base 位极易搞混：架构 1=x86/2=arm，填 2 会整晚下载 arm 包。
> ② base_select 选 1 只拉 base.ini（不含 env 组），导致 `env-tools-script`（lua-resty-egova，
> nacos 硬依赖）、`env-security-toolbox`、**`env-common-bin`（zookeeper_3.9.3.tgz 与
> kafka_2.12-3.6.0.tgz 的家，532MB）** 三包缺失——部署时 zookeeper/kafka/nacos 全部 failed=1。
> 这些包聚合在 env-common-bin 里，按 zookeeper 文件名在源站搜不到。选 2 拉 base+env-base 全量 6 包。
> 重跑 dl_v2.sh 已有包 wget -c 秒过，补选代价小。

成功判据：`/root`（或下载目录）下 ≥35 个 tar.gz，且**必须含**：
`oneinstall_v2-env-common-bin.tar.gz`、`oneinstall_v2-env-tools-script.tar.gz`、`oneinstall_v2-env-security-toolbox.tar.gz` 三个 env 组包；总大小 > 20G。

### 阶段 4：资源包完整性断言（关键 gate）

在 node1 上执行 SQL 文件结构性断言（LOCK/UNLOCK 配对、`-- Dump completed` 尾部检查）。

> ⚠️ cgdb.sql 坏包历史：上游 mysqldump 导出不完整时 LOCK/UNLOCK 数量不等。**不要尝试重下载**，直接推钉钉让麒舰侧重导源包。

#### 坏包重下规则（2026-11-08 实战）

- **env-common-bin-x86 的正确 URL 无 `kylinV10_x86/` 前缀**：`/one/v2/oneinstall_v2-env-common-bin-x86.tar.gz`（根目录，其余 env-repo/env-bin 等在 `kylinV10_x86/` 下）。按错误前缀下到的是 404 页面。
- **677M 大包需要 15-20 分钟**（源站到乌兰察布实测 7-10 MB/s）——`timeout 600` 必败（下到 329M 被 kill → unexpected end of file）。
- **wget 坏包修复公式：先删文件再 `wget -c`**。`rm -f dest && wget -c -t 20 -T 30 URL -O dest`：删除保证从零（不接坏前端），`-c` 保证会话内断连续传（不重头）；`-T 30` 断连自动重连，`-t 20` 重试上限。裸 `-c` 续传坏前端 = 把坏尾巴永远带着；无 `-c` 重试 = 每次断连从头。
- **gzip -t 校验是唯一可信断言**，文件大小接近不代表完整。

> ⚠️ **sshd 挂死**：对同一实例大量 paramiko 并发连接后，sshd 停止响应 banner（间歇 "Error reading SSH protocol banner" / WinError 10054）。重试无法恢复时，用 `aliyun ecs RebootInstance` 重置（实例 /root 数据保留）。

### 阶段 5：渲染配置 + 推送到 node1

根据 3 台实际私网 IP 渲染 `hosts.yml` 与 `eurbanpro_multi_server.yml`：
- `ip_web_uma.need_flag: 0`（UMA tomcat 包不在麒舰栈）
- TDengine v2 与 TDengine3 永不共置（6030 端口冲突）
- mysql 主库所在节点不跑 nacos / eurbanpro 等高负载微服务

> ⚠️ `hosts.yml` 字段名用 `ansible_ssh_host`（不是 `ansible_host`）；node1 自身公钥需加入自身 `authorized_keys`。

### 阶段 6：执行 install.sh 菜单 0→1→2→3

- `0` 建本地 repo → **必须再输入 yum 源端口**（如 `0\n7777\n`）：端口缺输入时菜单死循环追问（实测刷屏 26 万次直到 timeout）；端口被占用时菜单提示"已在使用，请更换其他端口"，换一个空闲端口重试
- `1` 装 ansible + ntp + jdk → tail /var/log/ansible.log 直到 PLAY RECAP 出现 failed=0
- `2` 加服务器 → **子菜单是 `0`(添加并执行免密)/`a`(rds)/`1`(删除)**：输入必须是 `2\n0\n`；喂 `q` 会"输入错误"后**核心转储**。完成后独立验证免密（`ssh root@P2 hostname`），不依赖 install rc
- `3` 部署应用 → 周五实测序列 `3\n2\n1\ny\ny\ny\n` → 并行 tail -f /var/log/ansible.log
- **判定纪律**：install.sh 菜单 read EOF 会死循环（rc=124 timeout 属预期），步骤成败看产物日志与独立验证，不看 rc

**fatal 检测**：grep `^fatal:.*FAILED!` 且**不是** `...ignoring`。

#### 各节点预期端口 checklist

| 节点 | 端口 |
|---|---|
| node1 | 22, 2181(kafka-zk), 8080/7777(nginx), 8848/9848/9849/7848(nacos), 9093(kafka), 30001/34761(minio) |
| node2 | 22, 3306/33060(mysql), 6380(redis), 6030/6035/6040/6041(TDengine) |
| node3 | 22, 5432(postgres), 6030(TDengine3), 其他 GIS 应用端口 |

## 节点分布预设

见 `config/node_roles.yml`，默认 `default_preset: 3-node-standard`。

固定约束（跨所有 preset）：
- TDengine v2 与 TDengine3 永不共置（6030 端口冲突）
- mysql 主库所在节点不跑 nacos / eurbanpro 等高负载微服务
- UMA tomcat 包不在麒舰栈，`ip_web_uma.need_flag` 恒为 0

## 钉钉推送规范

⚠️ **两条硬约束（2026-11-12 实测踩坑，违反会乱码 + 刷屏）**

1. **JSON 必须纯 ASCII**：中文一律走 `\uXXXX` 转义（`json.dumps(..., ensure_ascii=True)`）。
   直接 `-d "{\"...中文...\"}"` 经 Windows shell 传参会按本地代码页编码，钉钉端收到就是
   `遞🅿🅿🅿` 这种乱码。
2. **必须去重**：部署失败会重试，每轮都推会把群刷爆。同一内容 10 分钟内只推一次。

正确写法（`scripts/push_dingtalk.sh` 已实现）：

```bash
python - "$TITLE" "$BODY" > /tmp/_ding.json <<'PY'
import json, sys
t, b = sys.argv[1], sys.argv[2]
print(json.dumps({"msgtype":"text","text":{"content":f"#oneinstall {t}\n{b}"}}, ensure_ascii=True))
PY
MD5=$(md5sum /tmp/_ding.json | cut -d' ' -f1)
# 与上次 md5 相同且 < 600 秒 → 直接退出，不推
curl -s -H 'Content-Type: application/json' -X POST "$URL" --data-binary @/tmp/_ding.json
```

**禁止**再写内联 `-d "{...}"` 拼中文。

| 触发 | 标题 |
|---|---|
| 阶段 1 失败 | 【麒舰部署 · 采购失败】 |
| 阶段 2 失败 | 【麒舰部署 · 密钥分发失败】 |
| 阶段 3 失败 | 【麒舰部署 · 资源下载失败】 |
| 阶段 4 失败 | 【麒舰部署 · SQL 包损坏】 |
| 阶段 6 失败 | 【麒舰部署 · ansible 失败】 |
| **成功** | （不推钉钉，对话回显摘要） |

## 已知 pitfall 档案

1. **cgdb.sql 坏包**：务必执行阶段 4 SQL 断言
2. **dl_v2.sh display_web_app_select 子菜单**：`[dataflow-毕升采集]` 键含 `-` 触发子菜单，需额外追加 `0`
3. **Kylin V10 ansible 识别**：ansible 识别为 `Kylin Linux Advanced Server`，需在 `group_vars/all.yml` 补映射
4. **YAML null 值**：`eurbanpro_multi_server.yml` 中 `master:` / `slave:` 无值时必须显式写 `master: ""`
5. **install.sh stdin 被消费**：菜单 loop + yq 等子进程会消费 stdin，不可靠。可改为直接调底层脚本 `i_multi_software.sh` 绕过交互菜单
6. **openresty 端口自阻塞**：step 0 先启动 openresty 再问端口，已占用则死循环。手动完成 step 0
7. **Windows SSH 路径**：scp 本地路径用 `/d/git/...`（Git Bash）或 `D:/git/...`，不要用反斜杠
8. **aliyun-cli 必须加 --RegionId**：否则静默失败
9. **spot 实例公网 IP**：必须主动调 `AllocatePublicIpAddress`，不会自动分配
10. **dl_v2 菜单漂移（2026-11-06 实测）**：服务类型 **1=V14 智信云标准、2=麒舰平台微服务**（选 1 下错成 V14 包集 15G）；架构 **1=x86 / 2=arm**；麒舰不弹版本菜单直接默认 release720。以 os_image_map.yml（已修正）为准
11. **麒麟 V10 SP3 镜像缺 `/etc/systemd/system.conf.d`**（部分节点有部分没有）：common 角色「systemd 句柄 drop-in」task 直接 failed=1，连锁 **redis 安装失败、部署退出码 1**。部署前在三台 `mkdir -p /etc/systemd/system.conf.d`
12. **metadata.yml service 段 null → outlet_nginx 失败**：未部署的 service 型应用（eUrbanMIS/eUrbanMF/eUrbanSG/eGovaPublic/IMserver/statgather）写成 null，outlet_nginx 角色 `| default({})` 挡不住 None → `NoneType has no len()`，出口 nginx 路由不生成。修复：python3 把 service 段 null → `{}` 后重跑（续装）
13. **麒舰默认必须部署 m2（运管服）**：不是可选项（2026-11-06 用户确认）
14. **license 统一地址（乌兰察布）**：`egova_license_url: "172.21.133.146:11113"`（host:port 无 http:// 前缀），所有乌兰察布环境通用
15. **E 步解压布局（2026-11-09 用户纠正）**：`oneinstall_v2.sh` 在**当前目录**解包（code_latest 先解，落 `/root/oneinstall_v2` 工作区，kylin 属主+包内时间戳），成品拷到 `/egova/onekey_install/oneinstall_v2/`（install.sh 的家）。`/root/oneinstall_v2` 系正常 scratch，每次跑都会重建——**禁删**；E 成功判据 = `/egova/.../install.sh` 存在；step 0 成功判据 = `/egova/opt/repo/<os>` 建好 + `/etc/yum.repos.d/egova-oneinstall-local.repo` 存在
16. **远端自持 dl_v2 必须相对路径启动**：存活检测宽模式 `pgrep -f '[d]l_v2\.sh'`（v5.1，相对/绝对路径都认）+ `flock` 互斥，双跑已不可能（2026-11-09 上午双写坏包教训）。正确姿势：`cd /root && flock -n /root/dl_v2.lock bash dl_v2.sh < dl_input.txt`
17. **僵死 wget 只杀传输不杀编排**：ESTABLISHED + 50 秒 0 字节即判死，只 kill 该 wget 子进程；禁 kill dl_v2 主进程。断点续传默认禁用：凡 size>远端 Content-Length 或 gzip -t 失败，一律删包全新直下到 `.tmp`/fresh 名，验完 `mv` 原子替换（2026-11-09：跨版本续传 + 双写并发是两类坏包根因）
18. **完整性由 E 步解压兜底（2026-11-09 用户定，独立 gate 已拆）**：不再单独跑 gzip 全量循环；E 挂则从 init.log「失败」行抠坏包名→删包→真重跑→`wait_dl()` 等退→重跑 E，最多 2 轮
19. **运行中禁改脚本文件（血规则，2026-11-09 15:23 实测崩）**：bash 按字节偏移读脚本，实例运行中任何插入/删除都会让行号错位，跑飞到一半代码直接 `syntax error` 退出。改脚本前必须先确认无实例在跑（本地 `Get-CimInstance Win32_Process` 查 auto_deploy，或等实例正常退出）；只读不写是唯一安全操作
20. **416 语义与真值（2026-11-09 实测）**：`416 Range Not Satisfiable` = 本地≥远端，dl_v2 直接跳过——腐包若 size≥远端（如 env-repo 4.84G > 远端 3.45G）会被**永久跳过**，只能删包重下。当前真值：env-repo `3452585057`、common-bin-x86 `4414156589`；对不上就删包，别犹豫
21. **手动兜底（2026-11-09 用户实测）**：官方 dl_v2.sh 手跑一遍（菜单 3/1/1/2/2/空/账号/密码/faq/0）约 10 分钟即完工——自动流任何时候跑飞，先回这条路保底，再修脚本
22. **install.sh 操作台（2026-11-09 用户实测）**：E 完成后 `bash /egova/onekey_install/oneinstall_v2/install.sh` 进菜单，顺序 0（本地源，必追输 yum 端口）→1（ansible）→2（加服务器，需三机齐）→3（部署）。单机只能走到 1；`q` 退出不伤状态，可反复进
23. **远端长任务必须 setsid 脱离会话（血规则，2026-11-10 实测确认）**：脚本里用 `R ... &` 后台承接，SSH 通道一被回收（本地会话重启/后台 job 被 reap），远端下载进程就变"活着但不读"——连接仍 ESTABLISHED、Recv-Q 冻在 socket 缓冲上限（实测 4.7MB）、文件零增长、每次精确卡在 ~1.386GB。齐套姿势：`setsid nohup bash dl_v2.sh < dl_input.txt > /root/dl_run.log 2>&1 &`，命令 3 秒返回、通道立刻关闭、下载进入独立会话。**实证（2026-11-10）**：同一台 2U4G/40G 机器，旧版必僵在 1.386GB；改 setsid 后本地 Windows 整机重启，远端 pid 照跑，连续下到 3.99GB、env-repo 完整收齐，零干预。**末尾禁止追加 `< /dev/null`**（会覆盖 `< dl_input.txt`，菜单拿不到输入）
24. **跳过 install step 2（加服务器）必须手工补三件事（2026-11-10 实战，一次踩三个坑）**：
    `install.sh` 的 `add_host()` 是 `count+1` 递增，hosts.yml 已预填 node1/2/3 时再跑会加出 node4/node5，所以**必须跳过 step 2**；但 step 2 的 `add_a_server` 顺带做了三件必要的事，跳过就必须手工补：
    - **① os-release 规范化**：`scp node1:/etc/os-release → node2,node3`。node1 的已被改成 `NAME="kylin_x86"`，而新机是 `NAME="Kylin Linux Advanced Server"` / release `Lance`；nginx/common 等角色用 `when: ansible_distribution in ['kylin_x86',...]` 判定，不匹配就**静默 skip** → openresty 没装 → giscenter 报 `/usr/local/openresty/nginx/conf does not exist`
    - **② 本地 yum 源分发**：`mkdir -p /etc/yum.repos.d/backup && mv /etc/yum.repos.d/*.repo backup/`，再 `scp /etc/yum.repos.d/egova-oneinstall-local.repo root@<node>:/etc/yum.repos.d/` + `yum clean all && yum makecache`。缺了它 → `openresty 未找到匹配的包`
    - **③ SSH 免密**：node1 公钥入 node2/3 的 authorized_keys（本 skill 已在 C 段做）
    验证口径：`ansible -i inventory/hosts.yml all -m setup -a 'filter=ansible_distribution'` 三台必须都是 `kylin_x86`；被控机 `yum list available | grep -c openresty` 应 ≥4
25. **`/etc/group` 被 `chattr +i` 锁死导致 groupadd 失败（2026-11-10 实测）**：`fatal: groupadd：无法打开 /etc/group`。部署脚本会对 `/etc/passwd /etc/shadow /etc/group /etc/gshadow` 加 immutable 保护，解锁任务偶发不生效。诊断：`lsattr /etc/group` 若见 `i` 标志即中招。修复：三台 `chattr -i /etc/passwd /etc/shadow /etc/group /etc/gshadow`，`groupadd -f probe && groupdel probe` 验证后可重跑续装
26. **nacos 鉴权标识 KEY 模板写错导致就绪探测永远 403（2026-11-10 实测）**：`等待 nacos 服务完全启动(v3 命名空间接口可见)` 连续 24 次重试失败，但 nacos 其实活着（8848/9848 监听、UI 200）。真因：`ansible/roles/nacos/templates/docker-compose.yml.j2` 写成 `NACOS_AUTH_IDENTITY_KEY=eGovaNacos`，而 playbook 发的头是 `serverIdentity: eGovaNacos`——KEY 该填**头名称** `serverIdentity`，不是值。修复：`sed -i 's/NACOS_AUTH_IDENTITY_KEY=eGovaNacos/NACOS_AUTH_IDENTITY_KEY=serverIdentity/'`，重跑后 nacos 安装成功。**附带**：nacos 3.2.1 已移除 v1 OpenAPI（`/nacos/v1/ns/*` 返回 **501 Not Implemented**），任何用 v1 接口做健康探测的老脚本都会失效
27. **部署前必须先关 firewalld（血规则，2026-11-10 实测）**：麒麟/欧拉默认 `firewalld` 是 active，而部署脚本 `common` 角色只检查 **ufw**（麒麟根本没有），**完全不管 firewalld**。后果极具迷惑性：`deploy.flag` 显示 `done 0` 全绿，但入口 502、出口 nginx 日志 `connect() failed (113: No route to host)`；更狠的是应用启动时连不上 MySQL → `NoRouteToHostException` → HikariPool 初始化失败 → Spring 上下文起不来 → 端口永不监听（`ps` 里进程还在，看着像"启动慢"）。**部署第一步就在三台执行**：`systemctl stop firewalld && systemctl disable firewalld`（安全边界交给阿里云安全组；若必须保留防火墙，至少放行 3306/6380/8848/2182/8080/16000 等内网端口）。已经踩坑的补救：关完防火墙后 `systemctl restart` 所有 `micro-service` 单元，应用才会重新连库
28. **部署失败先查三个"沉默跳过"点（2026-11-10 排序）**：①`lsattr /etc/group` 有无 `i`；②三台 `ansible_distribution` 是否都是 `kylin_x86`；③被控机有没有 `egova-oneinstall-local.repo`。这三处任一不对，playbook 会给出看起来毫不相干的报错（组创建失败 / 目录不存在 / 包未找到），实际根因都在这里
29. **nacos 3.x 的健康探测坑（2026-11-10）**：`/nacos/v1/ns/*` 全部返回 **501 Not Implemented**（v1 OpenAPI 已移除），
    `/nacos/v1/console/health/readiness` 返回 **404**。可用的免鉴权探针：`/nacos/v1/ns/operator/metrics` → 200。
    判 403 时要区分：`{"code":10001,"message":"access denied","data":"...User not found..."}` = 鉴权头没被识别（见 pitfall 26），
    不是服务没起来
30. **两个工具层小坑（2026-11-11 补）**：
    ① `aliyun ecs DescribeInstances` 输出含控制字符时 `json.load` 会报 `Invalid control character`，改用 `--cli-query` JMESPath 直取，或 Python 侧先过滤 `<0x20` 字符再解析
    ② `rrun.py exec` 的 `out.read()` 会读到 EOF 才返回，对「远端 setsid 后台启动」这类命令会一直挂住——本地用异步发出 + 20 秒后靠远端状态确认，不要同步等待
31. **验收脚本自己会撒谎：nacos 注册数必须带 namespaceId（2026-11-18 实测，血规则）**：
    验收报「nacos 服务注册 totalCount=0，业务服务未接入配置中心」→ **先别信**。
    业务服务注入的是 `--NACOS_NAMESPACE=egova`（模板 `space_name` 默认 egova），全部注册在 `egova` 命名空间；
    而 `/nacos/v3/admin/ns/service/list` **不传 namespaceId 时默认查 `public`**，当然永远是 0。
    实测同一时刻：`public=0` / `egova=15`，服务日志有 `nacos registry, DEFAULT_GROUP <svc> <ip>:<port> register finished`。
    正确做法：从 `metadata.nacos.<key>.space_name` 取命名空间，查询时带 `&namespaceId=<space>`。
    判定口径：**先看服务日志有没有 `register finished`，再用带 namespaceId 的接口复核**，两者都空才判服务侧没接。
32. **`--SERVER_PORT` 不是所有服务都认（2026-11-18 实测）**：`httpfileservice` 只认 Netty 自己的 `--NETTY_PORT`，
    模板里写死 `--NETTY_PORT=8087` → 传 `--SERVER_PORT=10100` 却监听 8087，端口规划与实际永远不一致。
    同类检查法：改端口规划后，必须逐个服务确认「启动参数名」是否被应用真正消费（看进程 cmdline + `ss -tlnp` 是否落在规划端口），
    并把该服务的下游引用（依赖方 env、初始化 SQL 里的地址）一起改成变量，不能只改 metadata。
33. **`systemctl list-units '<glob>'` 匹配的是单元名，不是 Description（2026-11-18 实测）**：
    `revive_failed_units.yml` 用 `--state=failed 'micro-service*'` 找待救活单元，永远返回空——
    单元名是 `export.service`/`linglong.service`，`micro-service-xxx` 只是 Description。结果 export 失败一整夜无人自愈。
    正确写法：`systemctl list-units --state=failed --type=service --no-legend | grep -F 'micro-service-' | awk '{print $1}'`。
34. **上传脚本到 Linux 必须转 LF（2026-11-18 实测）**：Windows 侧编辑后的文件带 CRLF，scp 上去直接跑会
    `$'\r': command not found`、`RC=126` 或 `bash: ... 没有那个文件或目录`，表现像"脚本没执行"。
    上传后统一 `sed -i 's/\r$//' <file>`，并用 `bash <script>` 调用而不是依赖可执行位。
35. **验收脚本的另外两类经典误报（2026-11-18 已修，列入检查项）**：
    ① **URL 拼接重复端口**：只替换 `http://ip:` 前缀时，元数据里自带的 `8080` 会残留在路径里，拼出 `http://ip:80808080/x`
       → 表现为「全部入口不可达」。正确做法是把 `scheme + host[:port]` 整段替换成出口地址。
    ② **upstream 端口取错块**：`grep ':[0-9]+;' | head -1` 会先命中 `_frontend` 块的 8080，或命中注释行
       `# server 192.168.101.205:10000;`，以及 `IM*.upstream` 把 `IMserver.upstream` 也算进来。
       正确做法：去注释 → 优先 `_backend` 块 → 只认 `${app}.upstream` 与 `${app}_*.upstream` → 再退回 location 的 `proxy_pass`。
    → **skill 侧权威实现：`scripts/acc_verify.sh`**（自带以上全部修正口径），部署后优先用它。
36. **CentOS 7 安装基础软件直接 fatal：systemd 219 不预建 drop-in 目录（2026-11-18 实测）**：
    报错 `fatal: Destination directory /etc/systemd/system.conf.d does not exist`，`PLAY RECAP failed=1` ——
    装 mysql/redis 等任何走 `common` 角色的组件都会第一步就挂。
    根因：`common` 角色直接 `copy` 到 `/etc/systemd/system.conf.d/`、`/etc/systemd/user.conf.d/`，
    这两个目录 Kylin/UOS 自带，**CentOS 7（systemd 219）不预建**。
    ⚠️ **正确姿势是「按 OS 适配」，不是强行 `mkdir`**：把某发行版的目录约定硬塞给另一种发行版，
    等于用修 bug 的方式引入平台假设。做法：
    - `stat` 探测目录 → 存在才下发 drop-in（Kylin/UOS 行为不变），不存在就跳过并打提示
    - 两个 drop-in `copy` 都加 `failed_when: false`：limits 属加固项，永不打挂部署
    - **兜底放到单元级**：`microservice/templates/system.service.j2` 加 `LimitNOFILE=65535` / `LimitNPROC=4096`，
      否则没有全局 drop-in 的发行版仍拿系统默认 1024（真实隐患，比 fatal 更隐蔽）
    - 实测：CentOS 7 删掉目录后重跑 `ok=47 failed=0 ignored=0 skipped=76`，目录仍不存在，mysql 正常；
      麒麟侧两目录存在、`DefaultLimitNOFILE=65535`，行为不变
    同类隐患：`logrotate` 的 `dest=/etc/logrotate.d/egova/logrotate.d/{{ web_app_dir }}.conf`——
    这条路径是**我们自己建的命名空间**，预建父目录是对的；但它被 `ignore_errors` 吞掉，
    表现为「部署成功但日志不切割」。**`ignored` 不为 0 也要看**。
37. **nacos 安装的 4 个连环坑（2026-11-18 CentOS 7 实测，现场「nacos安装失败」）**：
    排查顺序建议按 1→4，前两个是致命项：
    1. **iptables 白名单把自己锁死（最像"服务没起来"，其实服务好着）**
       现象：控制台能起、8848 端口在听，但 `curl 127.0.0.1:8848` 返回 000/空；容器内直连 200。
       根因：`nacos_allow_ips` 用 YAML 折叠标量 `>-` 定义 → `set_fact` 得到带换行的**字符串**，
       `join(' ')`/`product()` 退化成按字符遍历，`172.16.7.161` 变成 `1 7 2 . …`，
       iptables 生成 `-s 1.0.0.0/32` 这类垃圾规则，且没放行 127.0.0.1 → 本机全 DROP。
       修法：set_fact 用**单行表达式**保证 list；脚本内加 IP 格式自检；显式 `-s 127.0.0.1 -j RETURN`；
       **下发后自检本机 8848，不通自动回滚规则**（可用性优先于端口收紧）。
    2. **失败后永远无法重试**：老逻辑「/egova/nacos 目录非空 → 整块跳过」，一次失败就再也装不上，
       而且跳过返回 0 → metadata 被记成 success（装不上却显示成功）。
       修法：目录非空时先探活 v3 接口，通才跳过，不通允许重入安装（复用数据不清库）。
       注意 `file_count=0` 时探测任务被 skip、没有 rc，要用 `(probe|default({})).get('rc',1)` 兜底。
    3. **就绪判据 / 断言抢跑**：只等端口监听会抢在 server 就绪前（实测差 15s），
       断言又是单发 `curl|grep -q` → 冷启动必挂。改成轮询 v3 接口 + 断言 `until/retries`。
    4. **derby 锁清理路径错**：锁在 `standalone-data/derby-data/db.lck`，
       老代码删 `standalone-data/db.lck` → 永远删不到，服务端残留锁起不来。
       修法：`find ... -name 'db.lck' -o -name 'dbex.lck' -delete`，判据改「接口不通才清」。
    验证口径：健康态重跑应 `changed≈11`（跳过安装）；停容器后重跑应 `changed≈23`（重入安装）且 8848=200。
38. **独立微服务部署三个"看不见"的坑（2026-11-19 独立复测回执）**：
    1. **菜单只有一层，没有分类层**：`i_microservice.sh` 第一层直接平铺 55 项服务。
       按旧文档先输 `3`（以为选"基础平台微服务"）实际会选中「悟空」。
       正确姿势：先只喂一个序号打印列表确认编号，再操作；本机实测 用户中心=`26`、httpfileservice=`10`。
    2. **`check_last_config` 会劫持选择**：metadata 里若存在同服务 `status=undeployed` 记录
       （如 `microservice.wukong.wukong_1`），脚本会优先恢复那条，表现为"选了 A 实际在配 B"。
       验证/部署前先清：`yq -i 'with(.microservice[]; .[] |= select(.status != "undeployed"))' metadata.yml`
    3. **netty 类服务的端口 ≠ metadata 端口**：`httpfileservice` 元数据与 `--SERVER_PORT` 都是 10100，
       但实际监听 `--NETTY_PORT=8087`（usercenter 的 `HTTP_FILE_ADDRESS` 也指向 8087）。
       判活一律用 `systemctl is-active <svc>` 或 `ss -tln | grep 8087`；
       验收脚本 `acc_verify.sh` 已改为 netty 端口优先。
    另：微服务安装后"状态兜底补记"只在 playbook 未写 success 但服务已起时触发；
    正常路径 role 会直接写 success，日志是「安装成功」而非「补记」，两种都算通过。
 38. **长命令阻塞读超时会被误判为失败（2026-11-19 实测，血规则）**：
     `rrun.py exec` 内部 `out.read()` 要读到 EOF 才返回，`exec_command(timeout=3600)` 一旦触发
     就抛 `paramiko.buffered_pipe.PipeTimeout`，本地脚本把它当成失败 `die`，
     但**服务端其实已经把活干完了**（实测：E 步 init 判失败，回头查 `install.sh` 已就位、`/egova` 55G）。
     正确姿势：install.sh 的 0/1/2/3 全部改成
     `setsid nohup timeout N bash install.sh < /root/sN.txt > /root/sN.log 2>&1 &` 异步发起，
     再用 `pgrep -f '[i]nstall\.sh'` 轮询「进程是否结束」，最后用**产物判据**确认（repo 目录 / ansible 版本 / 免密 / deploy.flag），
     永远不要用「本地命令返回码」当作服务端成败依据。参考实现：`scripts/phase_G_onward.sh`
 39. **Tomcat 传统应用在 `-security` 下全部起不来（2026-11-19 实测）**：
     `startup.sh` 写死 `catalina.sh start -security`，SecurityManager 依次拒绝
     `PropertyPermission "*" "read,write"`（Spring `WebUtils.setWebAppRootSystemProperty`）、
     `RuntimePermission "getClassLoader"`（log4j2）、`getenv.*` → 上下文启动失败 → 单元退出。
     逐项补权限不收敛。修法：`catalina.policy` 末尾追加 `grant { permission java.security.AllPermission; };`（测试环境），
     或把 `-security` 从 startup.sh 去掉。部署后必须自查 6 个单元：
     `systemctl is-active tomcat-{MIS,MF,UMA,GIS,SG,other}` + `ss -lnt` 端口双确认。
     ⚠️ `pgrep -f catalina` 会匹配到自己的命令行，不能用来判断应用是否真起来。
 40. **tomcat-other 的 8080 Connector 会跟出口 nginx 抢端口（2026-11-19 实测）**：
     同机 nginx 已占 8080，tomcat-other 仍保留 `port="8080"` 的 Connector → 绑定失败，
     表现为 18081 端口在听但 `curl` 一直 000（连接建立却无响应）。
     修法：用 Python 正则**整块删除** `<Connector executor="tomcatThreadPool" port="8080" .../>`。
     ⚠️ 不要用 shell 手工加 `<!-- -->` 注释：会插出 `--`，XML 直接报
     `SAXParseException: 注释中不能包含字符串 "--"`，整个 server.xml 起不来。
 41. **IMserver 应用没挂进 tomcat（2026-11-19 实测）**：
     `biz_type=other` 的 IMserver 解压在 `/egova/web/IMserver`，但 `tomcat-other/webapps` 里没有对应 entry，
     部署摘要却报 success。修法：`ln -s /egova/web/IMserver /egova/tomcat-other/webapps/IMserver`（属主 egova），
     重启后 `/IMserver/` 应 200。
 42. **渲染阶段用 `set -e` 会误杀整轮（2026-11-19 实测）**：
     `render.friday.txt` 里任一 `yq` 失败（版本新增/删除 key 很常见）都会让渲染脚本提前退出，
     `grep -q RENDER_OK` 判定失败 → 整轮 `die`，而服务端其实还能继续部署。
     修法：渲染脚本去掉 `set -e`，逐条 `try` 统计 `RENDER_ERRS`；
     判定改用**回读 hosts.yml 三台 IP 是否等于期望值**，不要依赖魔法字符串。
     ⚠️ 另注意：`all.yml` 的 `egova_license_url` 默认是空串，必须在渲染后**单独回读确认非空**，
     否则部署会因为 license 缺失而白跑一遍。
 43. **step3 不要模拟菜单按键，用官方非交互入口（2026-11-19 实测，血规则）**：
     新版 install.sh 的「3 应用服务部署」会先走全局参数（出口 nginx IP → 1 → 1 → 1 → q），
     再选产品线，然后进**依赖配置子菜单**（`1 mysql / 2 redis / 3 usercenter_redis / 4 nacos / y 确认 / q 退出`）。
     老的 `3/1/1/1/q/3/2/1/y×40` 序列会在这里被吃掉，脚本在子菜单里无限循环，
     日志只刷「mysql业务库还未选择依赖配置」，直到 timeout 被杀，**一条部署日志都不会产生**。
     正确做法：用仓库自带的
     ```bash
     cd /egova/onekey_install/oneinstall_v2
     setsid nohup env YES_COUNT=200 bash deploy_noninteractive.sh 2 1 > /root/deploy_ni.log 2>&1 &
     ```
     参数：产品线 `2`=麒舰平台微服务（3=业务平台微服务），部署方式 `1`=分布式。
     判据看 `/egova/log/oneinstall/deploy_YYYYMMDD_*.log` 是否生成 + `run_deploy_bg.sh` 进程在跑。
     ⚠️ 监控 flag 时**不要写 `cat flag || echo RUNNING`**——文件不存在会伪装成"正在跑"，
     白等几小时。必须先判 `[ -f flag ]`，不存在就明确报 NOFLAG。
 44. **两类「服务 active 但端口不监听」的真因与修法（2026-11-19 麒麟实机，血规则）**：
     单元 `StandardOutput=null`、`StandardError=null`，journald 里什么都没有，必须按 env 手工跑 jar 才看到真错。
     **A) gisserver（Jetty/GeoServer, JDK11）**
     - 报错 `org.apache.commons.cli.UnrecognizedOptionException: Unrecognized option: --NACOS_ENABLED=true`
     - 原因：它用 commons-cli，**不接受任何 `--NACOS_*` 参数**，而模板给它生成了全套
     - 修法：从 `gisserver.env` 删掉 `--NACOS_*` / `--SPRING_CLOUD_NACOS_*`；实测删完 16 秒启动、10120 在听
     - 实现：`scripts/strip_nacos_args.py`
     **B) linglong / materials（Spring Boot）**
     - 现象：启动约 **120 秒后**才报
       `Field nacosDiscoveryProperties in com.egova.security.NacosNameConfig required a bean of type
       'com.alibaba.cloud.nacos.NacosDiscoveryProperties' that could not be found`
     - 原因：业务侧 `NACOS_*` 变量没有真正打开 `spring.cloud.nacos.discovery.*`，自动配置不生效
     - 修法：env 追加 **Spring 规范属性名**（kebab-case 带点）
       ```
       --spring.cloud.nacos.discovery.enabled=true
       --spring.cloud.nacos.discovery.server-addr=<NACOS_URL 的 host:port>
       --spring.cloud.nacos.discovery.namespace=egova
       ```
       实测加完 10010 在听
     - **反例（别再试）**：`--SPRING_CLOUD_NACOS_DISCOVERY_ENABLED=true` 无效，会被应用当未知参数忽略。
       而且错误 120 秒才出现，**只跑 90 秒会得到"已修复"的假信号**——验证必须跑到端口真正监听。
     - 实现：`scripts/patch_env_spring.py`，编排：`scripts/fix_oauth_discovery2.sh`（auto_deploy H3 段调用）
     ⚠️ 改远端 env 禁用 `ssh ... "python3 - <<'PY' ... PY"` 嵌套 heredoc——三层引号会静默吃掉脚本，
     命令还返回 0。一律「本地写 .py → `rrun.py stdin` 落到远端 → `python3 /root/x.py <envfile>`」。
 45. **`systemctl is-active` = active 不代表服务可用（2026-11-19）**：
     服务在 restart 循环里，采样瞬间可能正好是 active；`NRestarts` 涨到 8-9 才是真相。
     判定口径必须三看：`is-active` + `ss -lnt | grep :<port>` + `NRestarts`。
     另外 `pgrep -f catalina` 会匹配到自己的命令行，不能用来判断应用是否真起来。
 46. **自定义镜像 root 口令未知时，用阿里云「云助手」重置（2026-11-19 openEuler 实测，关键解法）**：
     现象：新购 openEuler 镜像 SSH 全部 `Authentication failed`，但 sshd 明确允许 password；
     `ModifyInstanceAttribute --Password` + `RebootInstance` **无效**（该镜像没 cloud-init，密码注入不生效）。
     破解：走**云助手 RunCommand**，完全不依赖 SSH：
     ```bash
     aliyun ecs RunCommand --RegionId <region> --InstanceId.1 i-xxx --InstanceId.2 i-yyy \
       --Type RunShellScript --Name reset-root-pwd \
       --CommandContent "echo 'root:<ROOT_PASS>' | chpasswd; \
         sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config; \
         sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config; \
         systemctl restart sshd"
     aliyun ecs DescribeInvocationResults --RegionId <region> --InvokeId <InvokeId>
     ```
     ⚠️ `Output` 字段是 **base64**，必须 decode 才能读（正常会看到 `PWD_SET`）。
     前提：镜像内含云助手 agent（openEuler 这套有）。三台实测 `Success rc=0`，随后 SSH 立即可用。
 47. **自定义镜像不一定预置 SSH 密钥（2026-11-19 openEuler 实测）**：
     `[C] SSH 基础` 报 `SSH失败`，查 node1 `~/.ssh` 只有 `authorized_keys`/`known_hosts`，**没有 id_rsa** →
     `cat ~/.ssh/id_rsa.pub` 拿到空串，互信必然失败。
     修法：取公钥前先兜底生成
     ```bash
     [ -f ~/.ssh/id_rsa ] || ssh-keygen -t rsa -b 2048 -N '' -f ~/.ssh/id_rsa
     ```
     把 node1 公钥分发到 node2/3 时**不要用 sshpass**（镜像里没装），
     用本机 `rrun.py stdin <host> --cmd "cat >> ~/.ssh/authorized_keys" --input key.pub` 更稳。
     验证：`ssh -o BatchMode=yes root@<P2> hostname` 应返回 `qijian-node`。
 48. **openEuler 的 dl_v2 菜单（2026-11-19 实测）**：
     一级 `4 = 欧拉`（1 CentOS / 2 Ubuntu / 3 银河麒麟 / 4 欧拉 / 5 UOS / 6 其他）→
     二级 `1 = 欧拉 22.03` → 三级 `1 = x86` / `2 = ARM`。
     即 **DL_MENU = 4/1/1**（`config/os_image_map.yml` 里旧的 `[4,1,2]` 是错的）。
     探测方法：`printf '\n\n\n' | timeout 15 bash dl_v2.sh`，逐级回填看下一层菜单，不真下载。

 49. **重打 env 包丢失执行位 → `ENC()` 静默退化成明文（2026-11-21 实测，最坑的一条）**：
     现象：部署完成后所有微服务起不来，日志报
     `com.egova.security.crypto.EncryptException: SM4解密失败，密文格式错误`。
     链条：在 Windows 上解压/重打 tar → `src/bin/*` 丢了 x 位 → `cryptographic-tools` 执行报
     `Permission denied` → `filter_custom.encrypt_value` 捕获异常后 **return 原值**（静默降级）→
     模板把明文包成 `ENC(明文)` → 应用按 SM4 解密时格式校验失败。
     现场急救：`chmod +x` 掉 src/bin 下 ELF/shebang 文件；node2/3 没有 src/bin，要把
     `cryptographic-tools` 推过去；再把各 app 的 env 里非法 `ENC(...)` 批量重加密后重启。
     根治：`deploy/oneinstall_v2.sh` 解压后自动补执行位（提交 7057fce4）。
     通用教训：**加密/编码失败绝不能静默返回原值**，必须报错；否则故障点会漂移到应用侧。
 50. **dex 放置与 metadata 不一致（2026-11-21）**：
     metadata 记 `dex_1=node3`、`dex_2=node2`，实际只装了 node2 一份 →
     acc_verify 报 `dex_1 未监听 10020`。处理：把 dex 应用目录与 unit 拷到 node3 启动，
     保留 node2，两个实例都通过。遗留：单实例被记成两处的根因待查。
 51. **oneops 上传路径必须按 `OS_PATH_MAP`（2026-11-21）**：
     `dl_v2.sh` 里 `["openEuler_22.03_x86"]="openEuler22_x86"`，所以 env-repo/env-bin 要传到
     `/egova/one/v2/openEuler22_x86/`；`openEuler22_sp3_x86` 目录虽然存在但没有任何代码读它。
     通用包（common-bin / common-bin-<arch> / tools-script / security-toolbox）放 `/egova/one/v2/` 根。
     另：`jump-tunnel put` 常见"传完不返回"，要后台发起 + 轮询远端 `stat -c %s` 比对字节数。
 52. **升级 MySQL 8.4 要同时改三处（2026-11-20）**：
     ① `roles/mysql/templates/my.cnf.j2` 的 `skip-host-cache` 必须注释（8.4 已移除该选项，留着容器直接 abort）；
     ② `roles/benchmark_check` 不能再无条件 `ALTER USER ... IDENTIFIED WITH mysql_native_password`（8.4 无此插件），
        要按 `SELECT VERSION()` 判定，8.4+ 用默认 caching_sha2_password；
     ③ **版本变量必须与 env 包同步提交**（mysql_version/redis/nacos/kafka/zookeeper/tomcat），
        否则代码还去找旧文件名（`mysql-8.0.46.tar.gz`），而包里只有新文件，部署第一步就失败。

 53. **ARM 实例型号要选 Yitian 系列（2026-11-23）**：
     乌兰察布 **买得到 ARM**，但要用 `ecs.c7se/g7se/r7se`（Yitian 710）或 `ecs.c8y/g8y/r8y`（Yitian 710 新一代）；
     `ecs.g6r/c6r/g7r/c7r` 在该区会报 `InvalidResourceType.NotSupported`。
     `g8y.2xlarge`（8U32G）常售罄，可用 `r8y.2xlarge`，或去 B 区（vsw-0jlvkta1nuotmlm598ens）买。
     注意 `c8y` 是 1:2 机型（8U16G），整套栈建议用 32G 的 `g8y/r8y`。
 54. **阿里云没有 openEuler 22.03 的 arm64 镜像，需要自己导入（2026-11-23 实做成功）**：
     官方 qcow2：`https://repo.openeuler.org/openEuler-22.03-LTS-SP3/virtual_machine_img/aarch64/openEuler-22.03-LTS-SP3-aarch64.qcow2.xz`（375M）
     流程：下载 → `xz -d`（1.3G）→ 上传 OSS（Bucket 与实例同 region）→ `aliyun ecs ImportImage --Architecture arm64`
     ⚠️ **不要传 `--Platform`**，会报 `InvalidPlatform.Malformed`，省略即可成功。
     ⚠️ 导入的镜像**没有阿里云助手**，`RunCommand` 一直 Pending；`ModifyInstanceAttribute --Password` 也无效。
     设密码要在 `RunInstances` 时用 **`--UserData`（cloud-config）**：`chpasswd` + 打开 `PermitRootLogin/PasswordAuthentication` + 重启 sshd。
     另外导入镜像可能**不带默认安全组 22 端口规则**，要自己 `AuthorizeSecurityGroup --PortRange 22/22`。
 55. **OpenResty 的 aarch64 包官方有，不用自己编（2026-11-23 实测）**：
     `https://openresty.org/package/centos/8/aarch64` 提供 **openresty-1.31.8.1-1.el8 / openssl3 / pcre2 / zlib**，与 x86 版本完全一致。
     ⚠️ 在 openEuler 上 `$releasever` 是 `22.03LTS_SP3`，直接用官方 repo 会 404，要把 baseurl 写死成 `/centos/8/$basearch`。
     openEuler 自带的 openresty 只有 1.19.3.1，太老不能用。
 56. **四个容器镜像都原生支持 arm64（2026-11-23 实测）**：
     `mysql:8.4.11`、`redis:7.4.12`、`nacos/nacos-server:v3.2.4`、`rustfs/rustfs:1.0.6` 在 aarch64 上 `docker pull` 全部成功，
     ARM 轮不需要自建镜像，只需 `docker save` 后替换进 `common-bin-arm` 包。

 53. **部署机磁盘下限：安装机 ≥80G，其余节点 ≥50G（2026-11-23 用户明确要求）**：
     node1 是安装机，要放 env 包解压树 + web 应用包 + docker 镜像，实际占用很容易冲到 45G 以上
     （openEuler ARM 实测：解压树 17G + docker/数据 11G + web 包 17G = 45G）。
     只给 38G/40G 会在应用部署阶段爆盘，必须一开始就按 **node1 ≥80G、node2/node3 ≥50G** 采购。
     另：采购时系统盘直接给足，比中途挂数据盘 + 软链省事得多。

## 完成后对话回显模板

```
麒舰部署完成 ✓
采购：i-xxx / i-yyy / i-zzz（北京h区抢占式）
公网 IP：<n1>/<n2>/<n3>  私网 IP：<p1>/<p2>/<p3>
下载：32 包总计 <N>G，SQL 断言全通过
部署：ansible failed=0，端口 checklist 全部就绪
访问入口：http://<n1>:8080
自动释放：<次日 23:59>
```

## 部署后必跑：信创软件版本探测（xinchuang-pkg-probe）

⚠️ **本 skill 的终点不是「入口 200」，验收通过后必须接着跑 `xinchuang-pkg-probe`**（用户 2026-11-11 明确要求入册）。

**为什么必须跑**：麒麟/欧拉/UOS 节点上实际装了什么版本的 mysql、redis、nginx、openssl、glibc、jdk、docker、nacos 等 30 项第三方软件，只有部署完才知道。这些版本直接决定：
- 交付台账的准确性（哪些组件、什么版本、装在哪个 OS × CPU 组合上）
- CVE 风险面（老版本 nginx/openssl/glibc 是漏洞重灾区）
- 后续信创适配与漏洞响应的基准数据

**怎么跑**：
```
skill xinchuang-pkg-probe        # 或按 skill 内的参数化方式调起
```
它会把三台节点的实际版本按 `(软件 × OS × CPU)` 落矩阵表，按 `yyyymmdd-OS_VER` 批次落问题记录表，并打 CVE 风险标记。

**配套关系**：
- 与 `egova-security-scan` 配套：扫描机 → 目标节点；`xinchuang-pkg-probe` 可由扫描完成后自动链调，也可独立按参数调起
- 与 `build-pipeline` **无关**：那个是跨 OS 打 RPM/DEB 包，跟部署无先后关系

**执行顺序**：`qijian-deploy`（部署 + 入口 200）→ **`xinchuang-pkg-probe`（版本探测 + 台账 + CVE）** → 需要时再走漏洞响应流程

## 善后提醒

1. **改密**：出厂默认口令已不再写入脚本/文档；部署完成后按密钥管理要求立即改密（D15，历史口令需轮换）
2. **自动释放时间**：抢占式次日 23:59 被阿里云回收，长期使用请转按量付费
3. **浏览器验收**：访问 `http://<n1>:8080` 走一遍登录 + 关键菜单
4. **留痕**：把 3 个 InstanceId / 公网 IP / 本次 OS / preset 写入 memory
5. **跑信创版本探测**：`xinchuang-pkg-probe`（见上节，必跑）

## 脚本清单

- `scripts/auto_deploy.sh`：**全自动主脚本**（采购→部署→验收，无人值守）
- `scripts/rrun.py`：paramiko 远程执行/传文件（Windows 无 sshpass 的替代，auto_deploy.sh 依赖）
- `scripts/push_dingtalk.sh`：钉钉推送
- `config/os_image_map.yml`：OS → 镜像 → dl_v2 菜单映射（2026-11-06 已修正 arch/服务类型）
- `config/node_roles.yml`：节点分布预设（auto_deploy.sh 的 svc_map 与之对应）
- `scripts/deploy_record.py`：**部署后闭环**（部署记录 md + 可选 dws doc 发布，见下节）

## 部署后闭环（A 链：探测 → 包归属 → 部署记录）

`auto_deploy.sh` 在验收/总结之后追加了一段**受控钩子**（脚本末尾 `# ---------- K 部署后闭环 ----------`），
原有采购→部署→验收逻辑与退出码不变。钩子做三件事：

1. **版本探测**（可选）：只有同时设置 `PROBE_SCANNER` 与 `PROBE_NODES` 才调
   `xinchuang-pkg-probe/scripts/run.sh`，且固定传 `--dry-run`（只探测、不写矩阵）。
   产物落在 `$RUN_DIR/probe/`，并把 `parsed.json` / `result.json` / `probe_raw.txt`
   显式复制到 `$RUN_DIR/`。
2. **包归属推导**：调 `xinchuang-pkg-probe/scripts/package_provenance.py --dry-run`，
   输出 `$RUN_DIR/provenance.json`（只读推导，不写表）。
3. **部署记录**：调 `scripts/deploy_record.py` 生成本地 `$RUN_DIR/deploy_record.md`。
   缺什么输入就在记录里写「待确认」，不会中断部署。

### 直接命令

```bash
# 1) 自动：部署完成后带探测一起跑
PROBE_SCANNER=101.200.233.112 \
PROBE_NODES=101.200.85.159,101.200.180.202,101.200.151.219 \
bash scripts/auto_deploy.sh

# 2) 只补部署记录（不重新部署）
python -I scripts/deploy_record.py \
  --run-id 20261202T100000-qijian-auto-1202 \
  --workdir /d/opencode/file/2026-12-02 \
  --run-dir /d/opencode/file/2026-12-02/runs/20261202T100000-qijian-auto-1202 \
  --dry-run

# 3) 包归属推导（只读，输出 provenance.json）
python -I C:/Users/majq1/.agents/skills/xinchuang-pkg-probe/scripts/package_provenance.py \
  --dry-run --note-field-id szS5Anc \
  --manifest-members "$RUN_DIR/manifest_members.txt" \
  --out "$RUN_DIR/provenance.json"
```

### 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `PROBE_SCANNER` / `PROBE_NODES` | 空 | 同时非空才探测；节点逗号分隔 |
| `PROBE_SCANNER_KEY` | `~/.ssh/id_rsa` | 本机→扫描机私钥 |
| `PROBE_NODE_KEY` | `/root/.ssh/id_rsa` | 扫描机→节点私钥（扫描机上路径） |
| `RUN_ID` | `$(date +%Y%m%dT%H%M%S)-$INSTANCE_NAME` | 本次运行标识 |
| `RUN_DIR` | `$WORKDIR/runs/$RUN_ID` | 闭环产物目录（含 instances.txt 快照） |
| `RECORD_DOC` | `0` | `1` 才尝试发布在线文档 |
| `APPROVE_DEPLOY_DOC` | 空 | `approval_deploy_doc.json` 路径 |
| `RECORD_FOLDER` | 空 | 目标文档文件夹 nodeId/URL |
| `SECOPS_PUBLISH` | 空 | 必须为 `1` 才允许发布（第二把钥匙） |
| `PYTHON` | `python` | Windows 下的解释器命令 |
| `ONEINSTALL_REPO` | `D:/git/oneinstall_v2` | 包归属推导用的仓库根 |

### RUN_DIR 产物

```text
$RUN_DIR/
├── instances.txt            # 共享 instances.txt 的快照（同一天多次部署互不覆盖）
├── probe.log                # run.sh 输出
├── probe/<RUN_ID>/          # run.sh 原始产物
├── parsed.json              # probe 解析（复制）
├── result.json              # probe 汇总（复制）
├── probe_raw.txt            # probe 原始（复制）
├── provenance.json          # 包归属推导（含 evidence/conflicts）
├── provenance.log
├── deploy_record.md         # 部署记录（本地，总是生成）
└── deploy_record.log
```

### 失败处理（都不影响部署结论）

| 情况 | 处理 |
|---|---|
| 未设 `PROBE_SCANNER/PROBE_NODES` | 跳过探测，记录里写「待确认」，继续出记录 |
| 本机无 `python3`（run.sh 依赖） | 写 `probe.log` 说明后跳过，继续 |
| probe 失败 / 超时 | 记 `probe rc≠0`，`PROBE_RC` 只用于回显；部署结论不变 |
| `package_provenance.py` 失败 | 记 `provenance.log`，记录里包归属段写「待确认」 |
| `deploy_record.py` 失败 | 记 `deploy_record.log`，仅告警 |
| `RECORD_DOC=1` 但缺 approval 或 `SECOPS_PUBLISH!=1` | 只写本地 md，打印 `[gate]`，不发布 |
| `dws doc create` 失败 | 保留本地 md，返回非 0（由调用方决定是否重试），不重放创建 |

### 安全边界

- 钩子里的 probe 固定 `--dry-run`，**不写 AI 表格**；包归属只做推导，`package_provenance.py` 已无写表路径
  （唯一写表出口是 `update_aitable.py --backup-dir`，K 段不调用）。
- 在线文档发布需**双钥匙**：`approval_deploy_doc.json`（`scope=deploy_doc`、`run_id` 匹配、24h 内、
  有 `approved_by`）+ `SECOPS_PUBLISH=1`；缺一即只写本地 md。
- 不向钉钉群发消息；`notify` 仍是原有部署完成通知，闭环段不新增推送。
- `run.sh` 目前不支持 `--run-id/--no-update`，钩子用 `--dry-run` + 最新子目录复制来等价；
  等 run.sh 支持后改为直接传 `--run-id "$RUN_ID" --no-update` 即可。


---

<!-- feedback-channel v1 -->
## 反馈渠道

本技能已纳入企业反馈监控。使用中如遇「连续多轮仍未解决同一类问题」、「工具执行报错」，或你想主动反馈：

- 在装有 feedback-monitor 插件的 agent（opencode / Claude Code / 腾讯 WorkBuddy）中，会自动采集并（脱敏后）上报到企业反馈平台；
- 也可随时在 **skills-manager 应用 →「反馈 / 建议」** 手动提交，会自动记录关联技能与提交人。
