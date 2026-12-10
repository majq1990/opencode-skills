# 悟空3.0认证阅卷完整流程（通道⑥）

> 评分口径见 `grading_rules_wukong.md`；本文件是操作流程。
> 适用：悟空3.0考核（Moodle笔试 quiz256 + 悟空平台实操 + 钉钉阅卷分配表）

## 0. 前置

> 环境准备（采购/初始化/建号/延期/收尾）详见 `RUN_wukong_env.md`。
> ⛔ 开考前必读本文第 0.5 节「环境准备避坑清单」——清库红线 + 8 项验收。

- 阅卷表节点：`ZX6GRezwJl7Dba5Kijdk17GPVdqbropQ`（钉钉 sheet）
  - 主表 `st-f0fdfb04-5317`；马健权 `st-245b4f16-8174`；郭跃增 `st-8cf690ec-68143`；陈马钦 `st-8cf690ec-68118`；考官4 `st-1c19b83a-95359`；考官5 `st-1c19b83a-95588`
- 悟空平台：http://8.130.127.28:8080/wukong/index.html（考生账号=拼音全名+工号，密码 eGova@123）
- dws CLI：`node C:\Users\majq1\AppData\Roaming\npm\node_modules\dingtalk-workspace-cli\bin\dws.js`
- **网络**：本机代理 127.0.0.1:18083 会掐断到考核服务器的连接。所有浏览器/脚本直连，`NO_PROXY=127.0.0.1,localhost` 并清空 HTTP(S)_PROXY

## 1. 浏览器环境（headless CDP，避免与用户浏览器争抢）

```bash
# 启动独立 headless Chrome（一次，后续复用）
"C:/Program Files/Google/Chrome/Application/chrome.exe" --headless=new \
  --remote-debugging-port=9333 \
  --user-data-dir="D:/opencode/file/<date>/chrome-profile-grading" \
  --no-first-run --no-default-browser-check --window-size=1920,1080 about:blank
```

脚本（`scripts/wukong/`）：
- `wukong-actions.mjs login <username>` — 登录考生账号
- `wukong-actions.mjs open <url>` / `shot <file>` / `evaljs <jsfile>`
- `byurl.mjs <url关键词> <shot|click|evaljs> <arg>` — **按 URL 定位标签页**（CDP 页面顺序跨连接不稳定，禁止用索引定位）
- `reload_layers.mjs <url关键词> <out.json>` — 刷新页面并抓 page-layer/list + layer-menu/tree/list 响应
- `pull_page_config.js` — 在页面内回放 page/detail 拿接口分类/过滤器/交互链

## 0.5 环境准备（开考前必做，踩坑清单）

### ⛔ 清库红线（12-10 事故根因）
清脏数据**只能删 `creator<>'admin'` 的数据，admin 基础数据必须保留**：
```sql
-- ✅ 正确（10月做法）
DELETE FROM wukong.com_user WHERE username <> 'admin';
DELETE c FROM wukong_page_card c JOIN wukong_page p ON c.pageId=p.id WHERE p.creator<>'admin';
DELETE l FROM wukong_page_layer l JOIN wukong_page p ON l.pageId=p.id WHERE p.creator<>'admin';
DELETE s FROM wukong_page_sublayer s JOIN wukong_page_layer l ON s.layerId=l.id JOIN wukong_page p ON l.pageId=p.id WHERE p.creator<>'admin';
DELETE FROM wukong_page_label WHERE pageId IN (SELECT id FROM (SELECT id FROM wukong_page WHERE creator<>'admin') t);
DELETE FROM wukong_page WHERE creator<>'admin';
DELETE FROM wukong_project WHERE creator<>'admin';
DELETE FROM wukong_page_group WHERE creator<>'admin';
-- ❌ 绝对禁止：DELETE FROM wukong_page; / wukong_project;（连 admin 模板一起删）
```
**admin 的 302 个页面/7 个项目就是模板库**（风格模板 type=2、主题模板 type=4、专题模板 type=1/3、弹窗 type=6）。
删掉的后果：考生「模板中心」风格 tab 报「数据查询结果为空」、项目「主题」tab 显示「请先选择一个主题」、模板引用不了 → 考生无法完成 1.1/2.1.x 相关题目。

### 开考前必做验收（8 项）
1. `mysql -uroot -p'...' wukong -N -e "SELECT COUNT(*) FROM wukong_page WHERE creator='admin'"` → **必须 ≈300**（0 = 模板被删了）
2. 同查 `wukong_project WHERE creator='admin'` → 必须 ≈7
3. `SELECT COUNT(*) FROM wukong_page WHERE creator='admin' AND (name LIKE '%科技蓝%' OR name LIKE '%v3.0单屏%' OR name LIKE '%悟空认证大屏%')` → 必须 >0
4. 用**考生账号**浏览器实测：模板中心「风格」tab 有内容、「专题」tab 有【悟空认证大屏-城管秩序】、项目「主题」tab 能选 v3.0单屏
5. license：机器标识 = `ip link show` 的 MAC 去冒号（新机与镜像内置的授权 key 不同，别用旧 key）；有效期覆盖考核日+阅卷日
6. 服务：dex/wukong/wuneng/videocenter/mysqld 全 active
7. 考生账号：登录实测 ≥1 人（不是只 curl 200）
8. 脏数据清理后**再查一次 admin 数据量**，确认没误删

### 模板库缺失时的恢复流程（备用）
开一台同镜像临时实例 → `mysqldump` 整库 → 导入 live 库的中转库 `wukong_src` → 把 admin 的
`wukong_page / wukong_project / wukong_page_group / wukong_page_card / wukong_page_layer / wukong_page_sublayer`
按 creator='admin' 插回 live 库 → DROP 中转库 → 释放临时实例。
（前提：两机同 VPC 内网互通、live 库 mysqld 监听 3306 且 root@% 可远程）

### 云助手（aliyun ecs RunCommand）正确姿势
- 参数：`--InstanceId.1 <id>`（列表用 .1 后缀）、`--CommandContent` 传**明文脚本**（CLI 不解码 base64）
- 取结果：`DescribeInvocationResults --InvokeId`，Output 是 base64
- 走内网的两台机器互操作：用 **内网 IP**（`PrivateIpAddress`），不要走公网

### 其他坑
- `ecs.g6.2xlarge` 在 cn-wulanchabu-b 可能已停售 → 先 `DescribeAvailableResource` 查可用规格（u1-c1m4.2xlarge 等）
- 按量实例考完要**显式 StopInstance + DeleteInstance**，否则持续计费
- 账号到期时间默认 +1 YEAR，要全员延期得**无条件 UPDATE**（别加 `accountExpireTime < ...` 条件，那会漏掉本来就没到期的）
- 考试期间延长考生有效期不改变"是否作答"判定，看的是 `wukong_page` 里有无作品

## 2. 单个考生阅卷步骤

### 2.1 登录 + 找项目/页面
1. `wukong-actions.mjs login <账号>`
2. 打开 `#/space/project`，读项目列表（可能有多个项目，都要看）
3. 点项目卡片眼睛图标前，拦截 `window.open` 拿 view URL（含 projectId/pageId），不真开新页

### 2.2 项目搭建 1.1-1.4（行4-7）
项目配置页 `#/create-project/basic|theme|map|nav?id=<projectId>` 逐 tab 读：
- 基础：项目名称/分辨率 1920*1080/页签Logo（有图片）
- 主题：当前主题是否为 v3.0单屏-副本
- 地图：GIS服务地址 + 地图配置名称
- 导航：树结构层级（智能视频必须两级）

### 2.3 城管秩序大屏（行8-26）
**查看模式**（`#/view?id=<pageId>&project=<projectId>`）：
1. 整体截图（2.1.1 风格、2.1.2 卡片标题、地图是否渲染）
2. 点高发类型 tab → 截图（2.1.3 高发类型、2.3.1）
3. 与模板大屏（pageId `4813ea09-82da-4c95-923b-ea19f21e3fc8`，在每个考生的"我的大屏"里）对比
4. 交互测试：
   - 2.3.2：点左下高发来源行（限定 y>650 区域）→ 看案件列表弹窗+下拉框
   - 2.3.3：点案件卡 → 详情弹窗
   - 2.3.4：全局时间改"今日"→ 看哪些卡片数据变化（高发来源变0=联动生效）
   - 2.3.5：**先关案件图层菜单 → 点处置数 → 图层出现；再关 → 点按期处置率 → 不出现**
   - 2.5.1：切 近7天 tab → 图表变化；再到编辑模式查传参配置

**配置核查**（`reload_layers.mjs` + `pull_page_config.js`）：
- page-layer/list：图层清单、各层 extractor（视频图层看 status 三目；案件图层看 id/x/y）、菜单树（监控图层 menuType、子层）
- page/detail 回放：接口分类（悟能/接口合并/自定义）、extractors（热词过滤、实时告警 id）
- interaction/chain：交互链清单（38条=模板预置；链存在≠生效，仍需行为验证）

**编辑模式**（`#/create?id=...`）：
- 选中模块 → 右侧「数据」页 → 接入方式（静态/动态）+ 接口分类 + 过滤器
- 2.5.1 传参：tab 组件参数名 vs 卡片接收参数名 + 字段传递开关
- 2.6.2：级联图层配置里是否有 区县/街道/社区/单元图层 ID；网格菜单子层绑定

### 2.4 智能视频专题（行27-39）
打开 `#/view?id=<智能视频pageId>`：
- 识别成效（指标数）/识别类型（类数）/时段分析（多指标折线+时间tab）/最新识别案件（字段+swiper）/设备总览（指标）/违规高发类型（排名+时间tab）/违规高发区域（排名）/监控抓拍（播放器?）/设备状态 tab 等隐藏 tab 要点开
- 地图：视频设备图层打点、在线离线分类、案件热力效果
- 图层配置：`reload_layers.mjs` 看 摄像头点位/热力图层

### 2.5 写表
`python scripts/wukong/write_scores.py <考生列起列> <rows.json>`
- 每人 3 列（扣分/说明/得分），行 4-39
- 写后回读第 3 行验证合计
- 格式：`[["扣分","说明"], ...]` 共 36 行

## 3. 汇报与红线

- 每个考生写完后回读验证合计并汇报：各项扣分 + 总分
- 与人工核对结果不一致时，按人工意见修订（人工为准）
- 阅卷表是多人共享文档，写前确认 sheet id 和列位置（考生顺序：张凯军/宋振君/谭金万/杨旭光/李臻哲/吴贺添）
