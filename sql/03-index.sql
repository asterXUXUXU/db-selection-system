-- ============================================================
-- 选课与排课系统  03-index.sql （索引设计与创建）
-- 适用环境：MySQL 8.0+ / 库名 course_selection
--
-- 索引对比实验：一条索引 + 一组 EXPLAIN 对比
--   查询：查询拔尖成绩（>= 99）的有效选课记录
--         SELECT student_id, course_id, score
--         FROM enrollment
--         WHERE status = 'enrolled' AND score >= 99;
--   加索引前：type = ALL，全表扫描 205,022 行，EXPLAIN ANALYZE 约 142 ms
--   加索引后：idx_enrollment_status_score (status, score)
--            等值条件 status 在前 + score 范围在后，type = range，
--            实际读取 8,482 行，约 25 ms（见 docs/08 实验日志）
--   说明：同一索引下阈值改为 >= 95（结果约 2.5 万行、占比约 12%）时，
--         虽然 type 也是 range，但回表成本使实际耗时（约 191 ms）反而
--         高于全表扫描（约 153 ms）——索引并非"加了就快"，需结合选择率。
--
-- 说明：脚本可重复执行（先查 information_schema，索引已存在则跳过）。
--       想现场演示"删索引变慢"，执行：
--       DROP INDEX idx_enrollment_status_score ON enrollment;
-- ============================================================
USE course_selection;
SET NAMES utf8mb4;

-- ---------- 索引对比实验：enrollment(status, score) ----------
SET @idx_exists := (
  SELECT COUNT(*) FROM information_schema.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'enrollment'
    AND INDEX_NAME = 'idx_enrollment_status_score'
);
SET @ddl := IF(@idx_exists = 0,
  'ALTER TABLE enrollment ADD INDEX idx_enrollment_status_score (status, score)',
  'SELECT ''idx_enrollment_status_score 已存在，跳过'' AS note');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 查看建成后的索引
SELECT INDEX_NAME, SEQ_IN_INDEX, COLUMN_NAME, CARDINALITY
FROM information_schema.STATISTICS
WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'enrollment'
ORDER BY INDEX_NAME, SEQ_IN_INDEX;
