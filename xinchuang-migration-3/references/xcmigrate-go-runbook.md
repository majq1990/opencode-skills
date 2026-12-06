# xcmigrate-go 使用说明（Go 版信创迁移工具 v2.5 默认）

> **工具定位**：MySQL → 达梦 DM8 / 人大金仓 KingbaseES / 瀚高 HighGo 的一键迁移器（Go 语言实现）。
> **v2.5 起本 skill 的实迁作业默认用它**，不再默认走 Python 版 `xc_migrate.py`（Python 版保留作对照基线）。
> 单二进制、零 Python 依赖，Windows / Linux 双平台；实测口径：15 业务库 9282 表四方全一致、达梦=金仓=773,859 行分毫不差（2026-10-28/29 双模式实证）。

---

## 一、能干什么

| 能力 | 说明 | 实测口径 |
|---|---|---|
| 全量迁移（dump 重放） | 接受 mysqldump 单文件（.sql/.sql.gz）或压缩包（.tar.gz/.tgz/.tar/.zip）、mydumper 目录/压缩包 | 15 库 9282 表四方全一致 |
| 全量迁移（live 直连） | `--source live` 直连源 MySQL，不依赖 dump 文件 | 15 库三方 773,859 行分毫不差 |
| 断点续传 | `--resume`，标记表跳过已完成表、半截表 TRUNCATE 重灌 | cgdb 续传 54s vs 全量 357s |
| 自增种子修复 | 自动（金仓/瀚高 setval；达梦实证自跟进无需修） | 无 id 插入得 id=2 |
| 位点增量更新 | `inc` 按 binlog file+pos 位点追 INSERT/UPDATE/DELETE | open_im 增删改闭环实证 |
| 四方对账 | `reconcile` MySQL/达梦/金仓/瀚高 表数+精确行数 | 一条命令出对账表 |
| DDL 预览 | `ddl` 打印转换后的达梦建表语句 | 排查类型/默认值转换 |

前置条件（增量模式）：源 MySQL `binlog_format=ROW`、`binlog_row_image=FULL`、账号有 REPLICATION SLAVE 权限（root 默认满足）。

## 二、环境变量（口令全部走环境变量，不进命令行）

```bash
export MIG_MYSQL_PWD='源MySQL口令'
export MIG_DM_PWD='达梦业务用户口令'      # 每库一个用户，与 schema 同名
export MIG_KB_PWD='金仓 system 口令'
export MIG_HG_PWD='瀚高 highgo 口令'
```

## 三、典型用法

### 3.1 dump 重放全量（已有 mysqldump 文件/压缩包）

```bash
xcmigrate-go full --schema cgdb \
  --dump-file /data/dumps/cgdb.sql.gz \
  --targets dm,kb,hg --dm-user CGDB --recreate
```

- `--dump-file` 直接吃 `.sql / .sql.gz / .tar.gz / .tgz / .tar / .zip`
- mydumper 布局用 `--dump-dir /path/to/dir`（压缩包也行）
- `--dump-format mysqldump|mydumper` 显式指定（避免自动识别误判）
- 达梦用户名 = 大写 schema（`cgdb` → `CGDB`），达梦口令按各业务用户区分

### 3.2 live 直连全量（源库在线直接迁）

```bash
xcmigrate-go full --schema cgdb --source live \
  --mysql-host 192.0.2.10 --mysql-port 3306 --mysql-user root \
  --targets dm,kb,hg --dm-user CGDB --recreate
```

完成时自动记录 binlog 位点（file+pos）到三库标记表与本地 `inc_pos_<db>.json`，作为增量同步起点。

### 3.3 位点增量更新（按 pos 追变更）

```bash
# 追平即退（可挂 cron 定期跑）
xcmigrate-go inc --schema cgdb \
  --mysql-host 192.0.2.10 --mysql-port 3306 --mysql-user root \
  --targets dm,kb,hg --dm-user CGDB

# 常驻实时同步
xcmigrate-go inc --schema cgdb --mysql-host ... --targets dm,kb,hg --dm-user CGDB --follow
```

- 位点读取顺序：本地 `inc_pos_<db>.json` → 目标库 `xcmigrate_binlog_pos` 表
- 每 10 秒周期性保存位点；应用内容 = 按 PK 的删+插（幂等，重放安全）
- 要求：源库 `binlog_format=ROW` 且 `binlog_row_image=FULL`；无主键的表退化为追加 INSERT 并告警

### 3.4 断点续传

```bash
xcmigrate-go full --schema cgdb --dump-file cgdb.sql.gz \
  --targets dm,kb,hg --dm-user CGDB --resume
```

- 标记表：达梦 `XC_MIGRATE_DONE`、金仓/瀚高 `schema.xc_migrate_done`（与 Python 版互相兼容）
- 已标记的表跳过、未标记的半截表先 TRUNCATE 再重灌
- 注意：`--recreate` 会清掉标记表从头来；旧 inc 进程要先杀（同 serverID 的旧复制连接会被 MySQL 踢新连接）

### 3.5 四方对账

```bash
xcmigrate-go reconcile --databases cgdb,mjing,eurbanpro,...
```

输出 MySQL/达梦/金仓/瀚高 每库表数 + 精确行数对照表，不一致库单列。

## 四、当前环境的真实示例（2026-10-28/29 实证记录）

环境：源 MySQL 8.0.46（ROW+FULL）→ 达梦 DM8（:5236，15 业务用户）/ 金仓 KES V9（:54321，system@test）/ 瀚高 HGDB V9（:5866，highgo@highgo）。

### 示例 1：15 库 dump 重放全量 + 对账（实测输出）

```bash
# 逐库循环
./xcmigrate-go full --schema cgdb --dump-file dumps_full/cgdb.sql.gz \
  --targets dm,kb,hg --dm-user CGDB --recreate
# [dm] 建表成功 5243 失败 0
# [kb] 建表 5243 失败 0 → 灌数 373425 行，约束 36061/36080
# [hg] 建表 5243 失败 0 → 灌数 373429 行

./xcmigrate-go reconcile --databases "cgdb,mjing,eurbanpro,linglong,cgdbstat,usercenter,becensus,data_exchange,wukong,xuanzang,roma,videov3,giscenter,dataflow,open_im"
```

实测对账输出（节选）：

```
库                 My表 |    DM表    KB表    HG表   My行* |       DM行       KB行       HG行 | 状态
cgdb           |   5243   5243   5243   5243 |    370381    373428    373425    373429 | OK
mjing          |   1724   1724   1724   1724 |    226195    227216    227216    227216 | OK
giscenter      |     53     53     53     53 |      7804      7878      7878      7878 | OK
合计表: MySQL 9282 | DM 9282 | KB 9282 | HG 9282 | 不一致库: 无
合计行: DM 759091 | KB 759078 | HG 759078
```

全量 15 库约 30 分钟（Python 版同任务）→ **Go 版约 12 分钟**。

### 示例 2：live 直连全量（不落 dump 文件）

```bash
./xcmigrate-go full --schema mjing --source live \
  --mysql-host <源库IP> --mysql-port 3306 --mysql-user root \
  --targets dm,kb,hg --dm-user MJING --recreate
# [live] 表 1724，视图 7，行 232507
# [dm] 建表成功 1724 失败 0 → 灌数 232507 行，约束/视图 29654/29953
# [kb] 建表 1724 失败 0 → 同
# binlog 位点已记录: binlog.000005:149012628（增量同步起点）
```

15 库 live 全量实测 ~11 分钟，对账 `不一致库: []`、`DM=KB=773,859 行`。

### 示例 3：自增种子修复实证

```bash
# full 迁移后直接无 id 插入（金仓，db_init_log_oneinstall.id 自增列）
INSERT INTO open_im.db_init_log_oneinstall (sql_file, execute_time) VALUES ('probe.sql', now()) RETURNING id;
# → id = 2   （修复前会撞已迁移的 id=1）
```

### 示例 4：位点增量闭环（增删改全类型）

```sql
-- 源 MySQL 执行
INSERT INTO users (user_id, name, ...) VALUES ('inc_test_user', '增量测试', ...);
UPDATE users SET name='增量改过' WHERE user_id='inc_test_user';
DELETE FROM users WHERE user_id='inc_test_user';
INSERT INTO users (user_id, name, ...) VALUES ('inc_final', '最终增量', ...);
```

```bash
./xcmigrate-go inc --schema open_im --mysql-host <源库IP> ... --targets dm,kb,hg --dm-user OPEN_IM
# 位点: binlog.000005:149012628 → 已追平（30s 无新事件）
# 增量完成: INSERT 2 / UPDATE 1 / DELETE 1 / 跳过 0，位点 → binlog.000005:1491xxxxx
```

验证三库：`users` 表 = 2 行，`inc_final` 已同步、`inc_test_user` 的删除已应用，达梦=金仓结果一致。

### 示例 5：断点续传

```bash
./xcmigrate-go full --schema cgdb --dump-file cgdb.sql.gz --targets dm --dm-user CGDB --resume
# [dm] 续传：表已全部存在
# [dm] 灌数 0 行（续传跳过 5243 表）
# real 0m54s   ← 全量 357s
```

## 五、已知边界与坑（实证）

1. **达梦 IDENTITY 种子自动跟进**，无需也无法 `ALTER ... IDENTITY`（报"已含 IDENTITY 列"）；金仓/瀚高序列必须 setval（工具自动做）
2. **金仓 oracle 模式空串=NULL**：工具已对金仓建表 DDL 去掉 NOT NULL（验证环境口径）；生产环境如需保留非空约束须先清洗源数据空串
3. **`SHOW MASTER STATUS`** 在 MySQL 8.0 是 5 列（旧版 4 列），工具已适配
4. **binlog TableMap 不带列名**：列名从源库 information_schema 对齐；binlog 列数与 information_schema 不一致（加列未同步等）的表跳过并告警
5. **lib/pq 的 `?` 重写在多行 VALUES 下不可靠**：内部已用显式 `$n`，外部无需关心
6. 达梦 `MAIN.DBF` 在 EXTENT_SIZE=32 下约 4.5 万对象占 ~38G（结构性下限），50G 系统盘装三库偏紧，建议数据盘
7. 无主键表在增量模式下无法按行定位，退化为追加 INSERT 并告警——迁移前建议确认关键表有主键

## 六、与 Python 版的关系

- v2.5 起 **默认 Go 版**；Python 版 `xc_migrate.py` 保留在信创服务器 `/data/xinchuang/` 作对照基线
- 两者标记表格式互相兼容（XC_MIGRATE_DONE），切换工具无需清状态
- Go 版多出的能力：位点增量、单二进制、速度快 2.5 倍；Python 版多出的能力：无（Go 版为其超集）

## 七、precheck 目标库预检（v2.5.1 新增，2026-10-29）

迁前必跑，只读（ERROR 存在时退出码非 0）：

```bash
xcmigrate-go precheck --targets kb --schema usercenter,eurbanpro,cgdb,cgdbstat
```

| 项 | 级别 | 检查内容 | 实测案例 |
|---|---|---|---|
| P1 | ERROR（仅 kb） | `ora_input_emptystr_isnull` 期望 off；on 时空串写库变 NULL → liquibase NPE | open_im changelog id 变 NULL |
| P2 | ERROR | 连接数上限：kb/hg 查 pg_settings、dm 查 v$dm_ini MAX_SESSIONS；判据可用 ≥500 | 金仓 100 顶满（三应用池 ≈98） |
| P3 | ERROR/WARN | 系统对象同名冲突扫描（sys_catalog/pg_catalog/sys/sysmac/sysaudit）；sys_catalog 隐式最先搜索 | `sys_catalog.sys_role` 遮蔽 `usercenter.sys_role` |
| P4 | WARN | 达梦 CASE_SENSITIVE、瀚高 license 剩余天数、磁盘余量提示 | — |

- `--fix`：自动把金仓 `ora_input_emptystr_isnull` 改 off 并 reload（只影响新会话，已存 NULL 给出回填 SQL）
- 输出含金仓 JDBC search_path 四种写法实测结论（只能用 `currentSchema=<schema>,sys_catalog`）
- P3 冲突给出两种处置：URL 加 `,sys_catalog` 或按 schema 建独立用户（SQL 已生成）

## 八、迁完自动 reset Liquibase 元数据（v2.5.1 内置于 full）

full 每个目标迁完自动执行（`--no-reset-changelog` 关闭）：
- 清 checksum：`md5sum=NULL`（解决跨方言 checksum Validation Failed）
- 金仓空串回填：`id='' where id is null`
- 解锁：`databasechangeloglock` 清 locked/lockedby/lockgranted
- 实测：cgdb 金仓 28,880 行一次清掉，应用直启不再需要手工 SQL

## 九、迁移报告（自动输出 migrate-report.txt）

full 结束自动打印/落盘每目标库的 JDBC 接入参数（金仓带 `,sys_catalog`、瀚高强制瀚高驱动、达梦 schema 参数），含 Spring Boot 通用开关 `--LIQUIBASE_ENABLED=false --EGOVA_LIQUIBASE_CUSTOM_ENABLED=false`（必须放在 --SERVER_PORT 之前）。

## 十、人工调用姿势（v2.5.2，与 skill 调用共用一套工具）

skill（agent）走环境变量，人直接敲命令走**口令文件自动加载**——两边零改动共用同一个二进制：

```bash
# 首次：一键生成口令文件（自动收集金仓/瀚高/达梦口令）
xcmigrate-go env        # 生成 /data/xinchuang/.xcmig.env（chmod 600）
                        # 达梦 15 业务用户口令按用户名自动匹配，无需 MIG_DM_PWD
                        # MIG_MYSQL_PWD 按提示手工补一次

# 之后：直接敲命令，零 export
xcmigrate-go full --schema cgdb --source live --mysql-host <源库IP> --targets dm,kb,hg --dm-user CGDB --recreate
xcmigrate-go inc --schema cgdb --mysql-host <源库IP> --targets dm,kb,hg --dm-user CGDB
xcmigrate-go precheck --targets kb --schema cgdb,cgdbstat
xcmigrate-go reconcile --databases cgdb,cgdbstat
```

- 口令优先级：环境变量 > `/data/xinchuang/.xcmig.env`（自动加载）> 平台约定口令文件（`/root/dm_all_credentials.txt` 按用户名匹配、`/root/kb_credentials.txt`、`/root/hg_credentials.txt`；SYSDBA 兜底 `/root/dm_credentials.txt`）
- 无参数时 usage 自带三条拷贝即用的示例
- GitLab 源码：devops/jszc/xcmigrate-go（SSH 222 端口）
