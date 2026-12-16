-- ============================================================
-- 选课与排课系统  00-test-fixture.sql （测试夹具）
-- 适用环境：MySQL 8.0+ / 库名 course_selection
--
-- 作用：构造固定测试场景（课程 9001—9006，
--       学生 0000000001—0000000005），自包含地依赖的院系、教师、
--       教室、时间段也一并建立。
--
-- 使用约定：
--   1) 推荐加载顺序通常是 01-schema.sql → 00-test-fixture.sql →
--      04-procedures.sql，本脚本直接写表，不依赖存储过程。
--   2) 只删除并重建 9000 段夹具对象，不清空常规造数数据，
--      可重复执行。
--   3) 夹具的 course_stats 计数手工与明细对齐（1/0 等）。
-- ============================================================
USE course_selection;
SET NAMES utf8mb4;

-- ---------- 1) 清理旧的夹具数据（幂等，可重复执行）----------
DELETE FROM course_stats WHERE course_id BETWEEN 9001 AND 9006;
DELETE FROM waitlist     WHERE course_id BETWEEN 9001 AND 9006
                            OR student_id IN ('0000000001','0000000002','0000000003','0000000004','0000000005','0000000099');
DELETE FROM prerequisite WHERE course_id BETWEEN 9001 AND 9006
                            OR prereq_id BETWEEN 9001 AND 9006;
DELETE FROM enrollment   WHERE course_id BETWEEN 9001 AND 9006
                            OR student_id IN ('0000000001','0000000002','0000000003','0000000004','0000000005','0000000099');
DELETE FROM schedule     WHERE course_id BETWEEN 9001 AND 9006
                            OR room_id BETWEEN 9001 AND 9002
                            OR slot_id BETWEEN 9001 AND 9005
                            OR teacher_id BETWEEN 9001 AND 9003;
DELETE FROM course       WHERE course_id BETWEEN 9001 AND 9006;
DELETE FROM timeslot     WHERE slot_id BETWEEN 9001 AND 9005;
DELETE FROM classroom    WHERE room_id BETWEEN 9001 AND 9002;
DELETE FROM teacher      WHERE teacher_id BETWEEN 9001 AND 9003;
DELETE FROM student      WHERE student_id IN ('0000000001','0000000002','0000000003','0000000004','0000000005','0000000099');
DELETE FROM dept         WHERE dept_id = 9001;

-- ---------- 2) 基础对象 ----------
INSERT INTO dept (dept_id, name) VALUES (9001, '夹具测试学院');

INSERT INTO student (student_id, name, dept_id, grade) VALUES
  ('0000000001', '夹具学生1', 9001, 2025),
  ('0000000002', '夹具学生2', 9001, 2025),
  ('0000000003', '夹具学生3', 9001, 2025),
  ('0000000004', '夹具学生4', 9001, 2025),
  ('0000000005', '夹具学生5', 9001, 2025),
  ('0000000099', '夹具学生99', 9001, 2025);

INSERT INTO teacher (teacher_id, name, dept_id, title) VALUES
  (9001, '夹具教师甲', 9001, '教授'),
  (9002, '夹具教师乙', 9001, '副教授'),
  (9003, '夹具教师丙', 9001, '讲师');

INSERT INTO classroom (room_id, building, capacity) VALUES
  (9001, '夹具楼A', 60),
  (9002, '夹具楼B', 60);

INSERT INTO timeslot (slot_id, day_of_week, start_time, end_time) VALUES
  (9001, 1, '08:00:00', '09:40:00'),
  (9002, 1, '10:00:00', '11:40:00'),
  (9003, 1, '14:00:00', '15:40:00'),
  (9004, 2, '08:00:00', '09:40:00'),
  (9005, 2, '10:00:00', '11:40:00');

-- ---------- 3) 六门固定课程 ----------
-- 9001：未满，0000000001 已选          -> 重复选课应报"已选过"
-- 9002：已满（容量 1，占位学生 0099）  -> 应报"课程已满"
-- 9003：先修 9002，学生 0000000002 未通过 -> 应报"先修课未通过"
-- 9004：时间冲突对，0000000003 已选 9004 -> 再选 9005 应报"时间冲突"
-- 9005：与 9004 同一时间段（不同教室/教师）
-- 9006：已满，0000000005 已选，候补队首 0000000004 -> 退课自动递补
INSERT INTO course (course_id, name, credits, capacity, teacher_id, dept_id) VALUES
  (9001, '夹具课程9001-未满测重复选课', 3.0, 30, 9001, 9001),
  (9002, '夹具课程9002-已满测课程已满', 2.0,  1, 9002, 9001),
  (9003, '夹具课程9003-先修未通过',     3.0, 30, 9003, 9001),
  (9004, '夹具课程9004-与9005时间冲突', 2.0, 30, 9001, 9001),
  (9005, '夹具课程9005-与9004时间冲突', 2.0, 30, 9002, 9001),
  (9006, '夹具课程9006-退课递补',       1.0,  1, 9003, 9001);

-- 排课：9004 与 9005 共用时间段 9004（教室、教师不同，不违反三条唯一约束）
INSERT INTO schedule (course_id, room_id, slot_id, teacher_id) VALUES
  (9001, 9001, 9001, 9001),
  (9002, 9001, 9002, 9002),
  (9003, 9001, 9003, 9003),
  (9004, 9001, 9004, 9001),
  (9005, 9002, 9004, 9002),
  (9006, 9002, 9005, 9003);

-- ---------- 4) 选课明细 ----------
INSERT INTO enrollment (student_id, course_id, enroll_time, status, score) VALUES
  ('0000000001', 9001, '2026-09-01 09:00:00', 'enrolled', NULL),
  ('0000000099', 9002, '2026-09-01 09:00:00', 'enrolled', 85.00),
  ('0000000003', 9004, '2026-09-01 09:00:00', 'enrolled', NULL),
  ('0000000005', 9006, '2026-09-01 09:00:00', 'enrolled', NULL);

-- ---------- 5) 先修与候补 ----------
INSERT INTO prerequisite (course_id, prereq_id) VALUES (9003, 9002);

INSERT INTO waitlist (wait_id, student_id, course_id, join_time, priority) VALUES
  (9001, '0000000004', 9006, '2026-09-02 10:00:00', 1);

-- ---------- 6) 统计计数（与明细对齐）----------
INSERT INTO course_stats (course_id, enrolled_count, waitlist_count) VALUES
  (9001, 1, 0),
  (9002, 1, 0),
  (9003, 0, 0),
  (9004, 1, 0),
  (9005, 0, 0),
  (9006, 1, 1);

-- ---------- 7) 夹具自检输出 ----------
SELECT '夹具自检：课程数' AS item, COUNT(*) AS value FROM course WHERE course_id BETWEEN 9001 AND 9006
UNION ALL
SELECT '夹具自检：选课明细行数', COUNT(*) FROM enrollment WHERE course_id BETWEEN 9001 AND 9006
UNION ALL
SELECT '夹具自检：与统计不一致行数', COUNT(*)
FROM course_stats cs
JOIN course c ON c.course_id = cs.course_id
WHERE c.course_id BETWEEN 9001 AND 9006
  AND (cs.enrolled_count <> (SELECT COUNT(*) FROM enrollment e WHERE e.course_id = cs.course_id AND e.status = 'enrolled')
       OR cs.waitlist_count <> (SELECT COUNT(*) FROM waitlist w WHERE w.course_id = cs.course_id));
