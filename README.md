

- 数据库：MySQL 8.0.45，端口 3306，字符集 `utf8mb4`，库名 `course_selection`
- 客户端：DBeaver / mysql 命令行

## 环境信息

| 项目 | 值 |
|---|---|
| 本机 | Windows，MySQL Server 8.0.45（`C:\Program Files\MySQL\MySQL Server 8.0`） |
| 服务参数 | `lower_case_table_names=1`，`log_bin=ON`，`binlog_format=ROW`，默认隔离级别 `REPEATABLE-READ` |
| 数据库账号 | 本机 `root`（密码不入库，本地运行脚本时用环境变量 `MYSQL_PWD` 传入） |
| 复现方式 | 见下方"如何复现" |

> 安全约定：仓库内不保存任何明文密码；本地数据库连接信息放在仓库外的本地配置文件中（不提交）。

## 如何复现

> 注意：`sql/01-schema.sql` 会 `DROP TABLE` 后重建全部表，属于"重建式"脚本，**只对 `course_selection` 库执行**。

```bash
# 1) 建库建表（会重建 11 张表，清空数据）
mysql -h 127.0.0.1 -P 3306 -u root -p --default-character-set=utf8mb4 < sql/01-schema.sql

# 2) 后续脚本
# mysql ... < sql/02-seed.sql          # 批量造数（脚本生成，≥20 万选课）
# mysql ... < sql/00-test-fixture.sql  # 测试夹具（9001—9006）
# mysql ... < sql/03-index.sql         # 索引
# mysql ... < sql/04-procedures.sql    # sp_enroll / sp_drop / sp_waitlist / v_hot_courses
# mysql ... < sql/05-triggers.sql      # 触发器
# mysql ... < sql/06-security.sql      # 角色权限
```

## 目录结构

```text
db-selection-system/
├── README.md
├── docs/
│   ├── 01-需求规格与ER图.md
│   ├── 01-er-diagram.png       # 本人手绘 E-R 图（原图）
│   ├── 02-关系模式与规范化.md
│   ├── 08-实验日志.md
│   ├── 09-失败集.md
├── sql/
│   ├── 00-test-fixture.sql    # 测试夹具（9001—9006）
│   ├── 01-schema.sql          # 11 张表 DDL
│   ├── 02-seed.sql            # 批量造数（≥20 万选课，含自检）
│   ├── 03-index.sql           # 索引（已建 idx_enrollment_status_score）
│   └── 04-procedures.sql      # sp_enroll / sp_drop / sp_waitlist / v_hot_courses
└── evidence/
    ├── explain/
    ├── concurrency/
    ├── security/
    └── backup/
```

## 接口契约

- `sp_enroll(p_student CHAR(10), p_course INT)`：五类失败关键词 `课程不存在` / `课程已满` / `已选过` / `时间冲突` / `先修课未通过`
- `sp_drop(p_student CHAR(10), p_course INT)`：退课 + 自动递补队首；无可退记录时报错含 `没有可退`
- `sp_waitlist(p_student CHAR(10), p_course INT, p_priority INT)`：已选过该课拒绝，消息含 `已选过`
- 视图 `v_hot_courses`：至少包含 `course_id`、`course_name`、`enrolled_count`、`hot_rank`，`hot_rank` 用 `RANK()`
- 测试夹具：`sql/00-test-fixture.sql` 构造课程 `9001—9006` 与学生 `0000000001—0000000005` 的固定场景

## 设计要点速览

- 11 张表：`dept`、`student`、`teacher`、`course`、`classroom`、`timeslot`、`schedule`、`enrollment`、`prerequisite`、`waitlist`、`course_stats`
- 三条排课唯一约束：`(room_id, slot_id)`、`(course_id, slot_id)`、`(teacher_id, slot_id)`
- 选课唯一约束：`(student_id, course_id)`
- 主动冗余：`course_stats` 计数表、`schedule.teacher_id`，取舍与一致性保障见 `docs/02-关系模式与规范化.md`
