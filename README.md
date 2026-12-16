# 选课与排课系统 · 数据库工程（MySQL 8.0）

以 MySQL 8.0 为底座的选课与排课系统数据库设计与实现：从需求建模、关系模式与规范化、建表与约束、批量数据生成、索引与执行计划、存储过程 / 视图 / 触发器，到并发控制、权限与备份恢复，完整走通数据库工程闭环。

## 环境

| 项目 | 值 |
|---|---|
| 数据库 | MySQL 8.0（`C:\Program Files\MySQL\MySQL Server 8.0`），字符集 `utf8mb4`，库名 `course_selection` |
| 服务参数 | `lower_case_table_names=1`，`log_bin=ON`，`binlog_format=ROW`，默认隔离级别 `REPEATABLE-READ` |
| 客户端 | DBeaver / mysql 命令行 |
| 账号约定 | 本机 `root`，密码不入库；运行脚本时用 `MYSQL_PWD` 传入或交互输入 |

## 目录结构

```text
db-selection-system/
├── README.md
├── docs/
│   ├── 01-需求规格与ER图.md
│   ├── 01-er-diagram.png       # 手绘 E-R 图
│   ├── 02-关系模式与规范化.md
│   ├── 08-实验日志.md
│   └── 09-失败集.md
├── sql/
│   ├── 00-test-fixture.sql    # 测试夹具（课程 9001—9006、学生 0000000001—0000000005）
│   ├── 01-schema.sql          # 11 张表 DDL 与约束
│   ├── 02-seed.sql            # 批量造数（≥20 万条选课，含自检）
│   ├── 03-index.sql           # 索引（idx_enrollment_status_score 等）
│   └── 04-procedures.sql      # sp_enroll / sp_drop / sp_waitlist / v_hot_courses
└── evidence/
    ├── explain/               # EXPLAIN 对比记录
    ├── concurrency/
    ├── security/
    └── backup/
```

## 如何复现

> `sql/01-schema.sql` 会 `DROP TABLE` 后重建全部表，属于重建式脚本，**只对 `course_selection` 库执行**。

```bash
# 1) 建库建表（重建 11 张表，清空数据）
mysql -h 127.0.0.1 -P 3306 -u root -p --default-character-set=utf8mb4 < sql/01-schema.sql

# 2) 批量造数（生成 20 万条以上选课记录，含对账自检）
mysql -h 127.0.0.1 -P 3306 -u root -p --default-character-set=utf8mb4 < sql/02-seed.sql

# 3) 测试夹具
mysql -h 127.0.0.1 -P 3306 -u root -p --default-character-set=utf8mb4 < sql/00-test-fixture.sql

# 4) 索引
mysql -h 127.0.0.1 -P 3306 -u root -p --default-character-set=utf8mb4 < sql/03-index.sql

# 5) 存储过程与视图
mysql -h 127.0.0.1 -P 3306 -u root -p --default-character-set=utf8mb4 < sql/04-procedures.sql
```

## 数据库设计

### 表（11 张）

`dept`、`student`、`teacher`、`course`、`classroom`、`timeslot`、`schedule`、`enrollment`、`prerequisite`、`waitlist`、`course_stats`

### 关键约束

- 排课三条唯一约束：`(room_id, slot_id)`、`(course_id, slot_id)`、`(teacher_id, slot_id)` —— 同一教室、同一教师、同一课程在同一时段只能排一门。
- 选课唯一约束：`(student_id, course_id)`。
- 检查约束：学分/容量为正、职称范围、成绩 0—100、优先级 1—3、先修课程不能是自身等。
- 主动冗余：`course_stats` 计数表（`enrolled_count` / `waitlist_count`）与 `schedule.teacher_id`，取舍与一致性保障见 `docs/02-关系模式与规范化.md`。

### 存储过程与视图

| 对象 | 说明 |
|---|---|
| `sp_enroll(p_student, p_course)` | 五类失败校验：`课程不存在` / `课程已满` / `已选过` / `时间冲突` / `先修课未通过`；`FOR UPDATE` + 条件更新防超选 |
| `sp_drop(p_student, p_course)` | 退课并自动递补候补队首（同事务）；无可退记录报错含 `没有可退` |
| `sp_waitlist(p_student, p_course, p_priority)` | 加入候补；已选过该课拒绝，消息含 `已选过` |
| `v_hot_courses` | 热门课程：`course_id`、`course_name`、`enrolled_count`、`hot_rank`（`RANK()`） |

## 接口契约（测试夹具依赖）

- `sp_enroll(p_student CHAR(10), p_course INT)`：失败消息关键词 `课程不存在` / `课程已满` / `已选过` / `时间冲突` / `先修课未通过`
- `sp_drop(p_student CHAR(10), p_course INT)`：退课 + 自动递补队首；无可退记录时报错含 `没有可退`
- `sp_waitlist(p_student CHAR(10), p_course INT, p_priority INT)`：已选过该课拒绝，消息含 `已选过`
- 视图 `v_hot_courses`：至少包含 `course_id`、`course_name`、`enrolled_count`、`hot_rank`，`hot_rank` 用 `RANK()`
- 测试夹具：`sql/00-test-fixture.sql` 构造课程 `9001—9006` 与学生 `0000000001—0000000005` 的固定场景

## 文档

- `docs/01-需求规格与ER图.md`：信息项、业务规则、E-R 图与说明
- `docs/02-关系模式与规范化.md`：关系模式、函数依赖、1NF→3NF 分解、设计取舍
- `docs/08-实验日志.md`：实验过程记录（预测 → 操作 → 实际结果 → 差异解释）
- `docs/09-失败集.md`：失败案例与修复过程
- `evidence/explain/index-explain-compare.txt`：加索引前后 `EXPLAIN` / `EXPLAIN ANALYZE` 原始输出

## 配套项目

- `java-selection-system`：基于同一套 11 张表结构的 Java Swing 选课与排课管理系统（JDBC 调用本仓库的存储过程与视图）。
