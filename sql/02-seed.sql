-- ============================================================
-- 选课与排课系统  02-seed.sql （批量造数脚本，MySQL 8.0）
-- 依据：数据规模与业务规则约定
--
-- 特点：
--   * 全部由 SQL 脚本生成，不手敲；固定公式、无随机波动，可复现。
--   * 先清空业务表再灌入（幂等，可安全重跑）；依赖顺序：
--     院系→学生/教师/教室/时间段→课程→排课→选课→先修→候补→统计。
--   * 规模：50 院系 / 5000 学生 / 500 教师 / 1000 课程 / 100 教室 /
--     20 时间段 / 2000 排课 / ≥200000 选课（其中 5% 已退）/
--     504 先修（含深度 4 的先修链）/ 1000 候补（10 门课×100 人）。
--   * 可控场景：
--       - 满员课：课程 1—12（enrolled_count = capacity）
--       - 差 1 人满员：课程 13—24（enrolled_count = capacity - 1）
--       - 带候补的热门满员课：课程 1—10，每门 100 人候补
--       - 先修链：1000 → 999 → 998 → 997 → 996（深度 4）
-- ============================================================
USE course_selection;
SET NAMES utf8mb4;
SET SESSION cte_max_recursion_depth = 100000;

-- ---------- 0) 清空业务表，保证可重复执行 ----------
SET FOREIGN_KEY_CHECKS = 0;
TRUNCATE TABLE course_stats;
TRUNCATE TABLE waitlist;
TRUNCATE TABLE prerequisite;
TRUNCATE TABLE enrollment;
TRUNCATE TABLE schedule;
TRUNCATE TABLE course;
TRUNCATE TABLE timeslot;
TRUNCATE TABLE classroom;
TRUNCATE TABLE teacher;
TRUNCATE TABLE student;
TRUNCATE TABLE dept;
SET FOREIGN_KEY_CHECKS = 1;

-- 通用数字序列 1..5000（临时表，脚本结束自动消失）
DROP TEMPORARY TABLE IF EXISTS tmp_seq;
DROP TEMPORARY TABLE IF EXISTS tmp_w;
CREATE TEMPORARY TABLE tmp_seq (n INT NOT NULL PRIMARY KEY);
INSERT INTO tmp_seq (n)
WITH RECURSIVE seq(n) AS (
  SELECT 1
  UNION ALL
  SELECT n + 1 FROM seq WHERE n < 5000
)
SELECT n FROM seq;

-- 小序列 1..100（避免同一语句自连接同一张临时表：MySQL ERROR 1137）
DROP TEMPORARY TABLE IF EXISTS tmp_w;
CREATE TEMPORARY TABLE tmp_w (n INT NOT NULL PRIMARY KEY);
INSERT INTO tmp_w (n)
WITH RECURSIVE seq(n) AS (
  SELECT 1
  UNION ALL
  SELECT n + 1 FROM seq WHERE n < 100
)
SELECT n FROM seq;

-- ---------- 1) 基础数据 ----------
-- 50 个院系
INSERT INTO dept (name)
SELECT CONCAT('学院', LPAD(n, 2, '0')) FROM tmp_seq WHERE n <= 50 ORDER BY n;

-- 5000 名学生：学号 2021 + 6 位序号（定长 10 位），年级 2021—2024
INSERT INTO student (student_id, name, dept_id, grade)
SELECT CONCAT('2021', LPAD(n, 6, '0')),
       CONCAT('学生', LPAD(n, 4, '0')),
       1 + MOD(n - 1, 50),
       2021 + MOD(n - 1, 4)
FROM tmp_seq WHERE n <= 5000 ORDER BY n;

-- 500 名教师：四种职称循环出现
INSERT INTO teacher (name, dept_id, title)
SELECT CONCAT('教师', LPAD(n, 3, '0')),
       1 + MOD(n - 1, 50),
       CASE MOD(n - 1, 4)
         WHEN 0 THEN '助教'
         WHEN 1 THEN '讲师'
         WHEN 2 THEN '副教授'
         ELSE '教授'
       END
FROM tmp_seq WHERE n <= 500 ORDER BY n;

-- 100 间教室：5 栋教学楼，座位数 60—179
INSERT INTO classroom (building, capacity)
SELECT CONCAT('第', 1 + MOD(n - 1, 5), '教学楼'),
       60 + MOD(n * 7, 120)
FROM tmp_seq WHERE n <= 100 ORDER BY n;

-- 20 个时间段：周一至周五 × 每天 4 大节
INSERT INTO timeslot (day_of_week, start_time, end_time)
SELECT 1 + FLOOR((n - 1) / 4),
       CASE MOD(n - 1, 4)
         WHEN 0 THEN '08:00:00'
         WHEN 1 THEN '10:00:00'
         WHEN 2 THEN '14:00:00'
         ELSE '16:00:00'
       END,
       CASE MOD(n - 1, 4)
         WHEN 0 THEN '09:40:00'
         WHEN 1 THEN '11:40:00'
         WHEN 2 THEN '15:40:00'
         ELSE '17:40:00'
       END
FROM tmp_seq WHERE n <= 20 ORDER BY n;

-- 1000 门课程
-- 每门课目标已选人数 enrolled = 100 + MOD(n*37, 191) ∈ [100, 290]
-- 容量 capacity：
--   n <= 12  : = enrolled              → 满员课（12 门）
--   13..24   : = enrolled + 1          → 差 1 人满员（12 门）
--   其余     : = enrolled + 30..69     → 有余额
INSERT INTO course (name, credits, capacity, teacher_id, dept_id)
SELECT CONCAT(
         ELT(1 + MOD(n - 1, 10), '高等数学', '线性代数', '大学英语', '数据结构', '数据库原理',
             '操作系统', '计算机网络', '软件工程', '离散数学', '大学物理'),
         '-', LPAD(n, 4, '0')),
       CAST(1.0 + 0.5 * MOD(n - 1, 7) AS DECIMAL(3, 1)),
       CASE
         WHEN n <= 12 THEN 100 + MOD(n * 37, 191)
         WHEN n <= 24 THEN 100 + MOD(n * 37, 191) + 1
         ELSE 100 + MOD(n * 37, 191) + 30 + MOD(n * 11, 40)
       END,
       1 + MOD(n - 1, 500),
       1 + MOD(n - 1, 50)
FROM tmp_seq WHERE n <= 1000 ORDER BY n;

-- ---------- 2) 排课：2000 条（每门课 2 个班次），满足三条唯一约束 ----------
-- 教师 t 教两门课：t 与 t+500；4 个班次分别占 4 个互不相同的时间段
--   base = (t-1) mod 20；k=0/1 属于课程 t，k=2/3 属于课程 t+500
-- 每个时间段恰好 100 条排课 → 用 ROW_NUMBER 分配 1..100 号教室，
-- 从而 (room_id, slot_id)、(course_id, slot_id)、(teacher_id, slot_id) 均唯一
INSERT INTO schedule (course_id, room_id, slot_id, teacher_id)
SELECT x.course_id,
       ROW_NUMBER() OVER (PARTITION BY x.slot_id ORDER BY x.course_id, x.k) AS room_id,
       x.slot_id,
       x.teacher_id
FROM (
  SELECT t.n AS teacher_id,
         CASE WHEN k.k < 2 THEN t.n ELSE t.n + 500 END AS course_id,
         MOD(MOD(t.n - 1, 20) + CASE k.k
               WHEN 0 THEN 0
               WHEN 1 THEN 1
               WHEN 2 THEN 6
               WHEN 3 THEN 7
             END, 20) + 1 AS slot_id,
         k.k
  FROM tmp_seq t
  CROSS JOIN (SELECT 0 AS k UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3) k
  WHERE t.n <= 500
) x;

-- ---------- 3) 选课记录：每门课 enrolled 条已选 + 10 条已退 ----------
-- 学生编号在 1..5000 内按步长 53 取（与 5000 互质，保证同一门课内不重复）
-- 每门课后 10 条为 dropped，已退比例固定约 4.9%
INSERT INTO enrollment (student_id, course_id, enroll_time, status, score)
SELECT CONCAT('2021', LPAD(MOD(c.course_id * 37 + (n.n - 1) * 53, 5000) + 1, 6, '0')),
       c.course_id,
       DATE_ADD('2026-09-01 08:00:00',
                INTERVAL MOD(c.course_id * 17 + n.n * 31, 43200) MINUTE),
       CASE
         WHEN n.n > 100 + MOD(c.course_id * 37, 191) THEN 'dropped'
         ELSE 'enrolled'
       END,
       CASE
         WHEN n.n > 100 + MOD(c.course_id * 37, 191) THEN NULL
         ELSE 55 + MOD(c.course_id * 3 + (n.n - 1) * 7, 46)
       END
FROM course c
JOIN tmp_seq n ON n.n <= 110 + MOD(c.course_id * 37, 191)
WHERE c.course_id <= 1000;

-- ---------- 4) 先修关系：504 条，无环，含深度 4 的先修链 ----------
-- 链：1000 → 999 → 998 → 997 → 996（箭头表示"先修于"）
INSERT INTO prerequisite (course_id, prereq_id) VALUES
  (1000, 999), (999, 998), (998, 997), (997, 996);

-- 课程 101—600 各指定一门编号更小的先修课（只指向更小课程号，天然无环）
INSERT INTO prerequisite (course_id, prereq_id)
SELECT n.n, 1 + MOD(n.n * 13, n.n - 1)
FROM tmp_seq n
WHERE n.n BETWEEN 101 AND 600
ORDER BY n.n;

-- ---------- 5) 候补：课程 1—10 各 100 人，共 1000 条 ----------
-- 学号按步长 53 取在"已选学生"之后的第 400—499 位，确保不与该课已选学生重叠
-- join_time 逐分钟递增（不同），priority 在 1/2/3 间循环，用于验证排序递补
INSERT INTO waitlist (student_id, course_id, join_time, priority)
SELECT CONCAT('2021', LPAD(MOD(c.n * 37 + (399 + w.n) * 53, 5000) + 1, 6, '0')),
       c.n,
       DATE_ADD('2026-09-05 09:00:00', INTERVAL (w.n * 7 + c.n * 3) MINUTE),
       1 + MOD(w.n - 1, 3)
FROM tmp_seq c
JOIN tmp_w w ON w.n <= 100
WHERE c.n <= 10;

-- ---------- 6) 回填课程统计（与明细完全对账）----------
INSERT INTO course_stats (course_id, enrolled_count, waitlist_count)
SELECT c.course_id,
       COALESCE(e.cnt, 0),
       COALESCE(w.cnt, 0)
FROM course c
LEFT JOIN (
  SELECT course_id, COUNT(*) AS cnt
  FROM enrollment WHERE status = 'enrolled'
  GROUP BY course_id
) e ON e.course_id = c.course_id
LEFT JOIN (
  SELECT course_id, COUNT(*) AS cnt
  FROM waitlist
  GROUP BY course_id
) w ON w.course_id = c.course_id;

-- 刷新统计信息
ANALYZE TABLE dept, student, teacher, course, classroom, timeslot,
              schedule, enrollment, prerequisite, waitlist, course_stats;

-- ---------- 7) 造数自检输出 ----------
SELECT '各表行数' AS check_item, CONCAT('dept=', (SELECT COUNT(*) FROM dept),
       ', student=', (SELECT COUNT(*) FROM student),
       ', teacher=', (SELECT COUNT(*) FROM teacher),
       ', course=', (SELECT COUNT(*) FROM course),
       ', classroom=', (SELECT COUNT(*) FROM classroom),
       ', timeslot=', (SELECT COUNT(*) FROM timeslot),
       ', schedule=', (SELECT COUNT(*) FROM schedule),
       ', enrollment=', (SELECT COUNT(*) FROM enrollment),
       ', prerequisite=', (SELECT COUNT(*) FROM prerequisite),
       ', waitlist=', (SELECT COUNT(*) FROM waitlist),
       ', course_stats=', (SELECT COUNT(*) FROM course_stats)) AS value
UNION ALL
SELECT '已退比例(%)', ROUND(100 * (SELECT COUNT(*) FROM enrollment WHERE status = 'dropped')
       / (SELECT COUNT(*) FROM enrollment), 2)
UNION ALL
SELECT '满员课数量(应≥10)', COUNT(*)
FROM course_stats cs JOIN course c ON c.course_id = cs.course_id
WHERE cs.enrolled_count = c.capacity
UNION ALL
SELECT '差1人满员课数量(应≥10)', COUNT(*)
FROM course_stats cs JOIN course c ON c.course_id = cs.course_id
WHERE cs.enrolled_count = c.capacity - 1
UNION ALL
SELECT '有候补的课程数(每门≥20人)', COUNT(*)
FROM (SELECT course_id FROM waitlist GROUP BY course_id HAVING COUNT(*) >= 20) t
UNION ALL
SELECT '候补总人数(应≥1000)', COUNT(*) FROM waitlist
UNION ALL
SELECT '对账不一致行数(应为0)', COUNT(*)
FROM course_stats cs
JOIN course c ON c.course_id = cs.course_id
WHERE cs.enrolled_count <> (SELECT COUNT(*) FROM enrollment e
                            WHERE e.course_id = cs.course_id AND e.status = 'enrolled')
   OR cs.waitlist_count <> (SELECT COUNT(*) FROM waitlist w WHERE w.course_id = cs.course_id)
UNION ALL
SELECT '缺少统计行的课程数(应为0)', COUNT(*)
FROM course c LEFT JOIN course_stats cs ON cs.course_id = c.course_id
WHERE cs.course_id IS NULL;

-- 场景编号（用于实验日志登记）
SELECT '满员课编号' AS scenario, GROUP_CONCAT(course_id ORDER BY course_id) AS ids
FROM (SELECT cs.course_id FROM course_stats cs JOIN course c ON c.course_id = cs.course_id
      WHERE cs.enrolled_count = c.capacity ORDER BY cs.course_id) t
UNION ALL
SELECT '差1人满员编号', GROUP_CONCAT(course_id ORDER BY course_id)
FROM (SELECT cs.course_id FROM course_stats cs JOIN course c ON c.course_id = cs.course_id
      WHERE cs.enrolled_count = c.capacity - 1 ORDER BY cs.course_id) t
UNION ALL
SELECT '候补课程编号', GROUP_CONCAT(course_id ORDER BY course_id)
FROM (SELECT course_id FROM waitlist GROUP BY course_id HAVING COUNT(*) >= 20 ORDER BY course_id) t;

-- 先修链深度自检（从课程 1000 向下递归，预期最大深度 4）
WITH RECURSIVE chain AS (
  SELECT course_id, prereq_id, 1 AS depth
  FROM prerequisite WHERE course_id = 1000
  UNION ALL
  SELECT p.course_id, p.prereq_id, ch.depth + 1
  FROM prerequisite p
  JOIN chain ch ON p.course_id = ch.prereq_id
  WHERE ch.depth < 20
)
SELECT '先修链最大深度(从1000号课起，应≥3)' AS check_item, MAX(depth) AS value FROM chain;

DROP TEMPORARY TABLE IF EXISTS tmp_seq;
DROP TEMPORARY TABLE IF EXISTS tmp_w;
