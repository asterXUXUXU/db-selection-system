-- ============================================================
-- 选课与排课系统  04-procedures.sql
-- 对外接口：sp_enroll / sp_drop / sp_waitlist / v_hot_courses
-- 依据：选课与排课业务规则约定
--
-- 约定：
--   * 每个过程用显式事务 START TRANSACTION ... COMMIT，任一校验
--     失败即 SIGNAL SQLSTATE '45000'，EXIT HANDLER 回滚后 RESIGNAL。
--   * 失败关键词严格保留：课程不存在 / 课程已满 / 已选过 /
--     时间冲突 / 先修课未通过 / 没有可退。
--   * 容量扣减使用"条件更新"（WHERE enrolled_count < capacity），
--     在 InnoDB 行锁下串行化同一课程的名额竞争，防止超选。
--   * course_stats 冗余计数与选课/退课/候补明细在同一事务内维护。
-- ============================================================
USE course_selection;
SET NAMES utf8mb4;

DROP PROCEDURE IF EXISTS sp_enroll;
DROP PROCEDURE IF EXISTS sp_drop;
DROP PROCEDURE IF EXISTS sp_waitlist;

DELIMITER //

-- ------------------------------------------------------------
-- sp_enroll(p_student, p_course)
-- 五项校验顺序：课程存在 → 名额未满 → 未重复选 → 无时间冲突 → 先修通过
-- ------------------------------------------------------------
CREATE PROCEDURE sp_enroll(IN p_student CHAR(10), IN p_course INT)
proc: BEGIN
  DECLARE v_student          CHAR(10)     DEFAULT NULL;
  DECLARE v_capacity         INT          DEFAULT NULL;
  DECLARE v_enrolled         INT          DEFAULT NULL;
  DECLARE v_enroll_id        BIGINT       DEFAULT NULL;
  DECLARE v_enroll_status    VARCHAR(10)  DEFAULT NULL;
  DECLARE v_conflict_cnt     INT          DEFAULT 0;
  DECLARE v_missing_prereq   INT          DEFAULT 0;
  DECLARE v_wait_id          BIGINT       DEFAULT NULL;
  DECLARE v_found            TINYINT      DEFAULT 1;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_found = 0;

  START TRANSACTION;

  -- 0) 学生必须存在；锁住该学生行，串行化同一学生的并发操作
  SET v_found = 1;
  SELECT student_id INTO v_student
  FROM student WHERE student_id = p_student
  FOR UPDATE;
  IF v_found = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '学生不存在';
  END IF;

  -- 1) 课程必须存在
  SET v_found = 1;
  SELECT capacity INTO v_capacity
  FROM course WHERE course_id = p_course;
  IF v_found = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '课程不存在';
  END IF;

  -- 兼容直接 INSERT 课程但尚未建统计行的情况
  INSERT IGNORE INTO course_stats (course_id, enrolled_count, waitlist_count)
  VALUES (p_course, 0, 0);

  -- 2) 容量校验（快照读，真正的并发兜底在下面条件更新）
  SELECT enrolled_count INTO v_enrolled
  FROM course_stats WHERE course_id = p_course;
  IF v_enrolled >= v_capacity THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '课程已满';
  END IF;

  -- 3) 已选过校验（已退记录允许重新选课，后面改回 enrolled）
  SET v_enroll_id = NULL;
  SET v_enroll_status = NULL;
  SET v_found = 1;
  SELECT enroll_id, status INTO v_enroll_id, v_enroll_status
  FROM enrollment
  WHERE student_id = p_student AND course_id = p_course
  FOR UPDATE;
  IF v_found = 1 AND v_enroll_status = 'enrolled' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '已选过该课程';
  END IF;

  -- 4) 时间冲突：目标课程任一班次与该生已选课程班次共享 slot_id 即冲突
  SET v_conflict_cnt = 0;
  SELECT COUNT(*) INTO v_conflict_cnt
  FROM schedule s_new
  JOIN schedule s_old ON s_old.slot_id = s_new.slot_id
  JOIN enrollment e   ON e.course_id = s_old.course_id
                     AND e.student_id = p_student
                     AND e.status = 'enrolled'
  WHERE s_new.course_id = p_course;
  IF v_conflict_cnt > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '时间冲突：与已选课程上课时间重叠';
  END IF;

  -- 5) 先修课：每门先修课都必须已选且成绩 >= 60；没有成绩或未选均算未通过
  SET v_missing_prereq = 0;
  SELECT COUNT(*) INTO v_missing_prereq
  FROM prerequisite p
  WHERE p.course_id = p_course
    AND NOT EXISTS (
      SELECT 1 FROM enrollment e
      WHERE e.student_id = p_student
        AND e.course_id = p.prereq_id
        AND e.status = 'enrolled'
        AND e.score IS NOT NULL
        AND e.score >= 60
    );
  IF v_missing_prereq > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '先修课未通过';
  END IF;

  -- 若该生原本在本课候补队列里，直接选课后应移出队列，避免重复占位
  SET v_wait_id = NULL;
  SET v_found = 1;
  SELECT wait_id INTO v_wait_id
  FROM waitlist
  WHERE student_id = p_student AND course_id = p_course
  FOR UPDATE;
  IF v_found = 1 THEN
    DELETE FROM waitlist WHERE wait_id = v_wait_id;
    UPDATE course_stats
    SET waitlist_count = GREATEST(waitlist_count - 1, 0)
    WHERE course_id = p_course;
  END IF;

  -- 6) 原子占名额：只有 enrolled_count < capacity 时才能 +1（防超选关键）
  UPDATE course_stats cs
  JOIN course c ON c.course_id = cs.course_id
  SET cs.enrolled_count = cs.enrolled_count + 1
  WHERE cs.course_id = p_course
    AND cs.enrolled_count < c.capacity;
  IF ROW_COUNT() = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '课程已满';
  END IF;

  -- 7) 写选课明细：无记录则插入；曾退课则复用原行改回 enrolled
  IF v_enroll_id IS NOT NULL THEN
    UPDATE enrollment
    SET status = 'enrolled', score = NULL, enroll_time = NOW()
    WHERE enroll_id = v_enroll_id;
  ELSE
    INSERT INTO enrollment (student_id, course_id, enroll_time, status, score)
    VALUES (p_student, p_course, NOW(), 'enrolled', NULL);
  END IF;

  COMMIT;
END//

-- ------------------------------------------------------------
-- sp_drop(p_student, p_course)
-- 退课 + 同事务按 priority/join_time/wait_id 递补队首
-- ------------------------------------------------------------
CREATE PROCEDURE sp_drop(IN p_student CHAR(10), IN p_course INT)
proc: BEGIN
  DECLARE v_enroll_id        BIGINT       DEFAULT NULL;
  DECLARE v_wait_id          BIGINT       DEFAULT NULL;
  DECLARE v_next_student     CHAR(10)     DEFAULT NULL;
  DECLARE v_next_enroll_id   BIGINT       DEFAULT NULL;
  DECLARE v_found            TINYINT      DEFAULT 1;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_found = 0;

  START TRANSACTION;

  -- 1) 必须有该生该课的"已选"记录可退
  SET v_found = 1;
  SELECT enroll_id INTO v_enroll_id
  FROM enrollment
  WHERE student_id = p_student AND course_id = p_course AND status = 'enrolled'
  FOR UPDATE;
  IF v_found = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '没有可退的选课记录';
  END IF;

  INSERT IGNORE INTO course_stats (course_id, enrolled_count, waitlist_count)
  VALUES (p_course, 0, 0);

  -- 2) 置为已退，已选人数减一
  UPDATE enrollment
  SET status = 'dropped', score = NULL
  WHERE enroll_id = v_enroll_id;

  UPDATE course_stats
  SET enrolled_count = GREATEST(enrolled_count - 1, 0)
  WHERE course_id = p_course;

  -- 3) 找候补队首（跳过已在读该课的学生），按优先级升序、加入时间升序、编号升序
  SET v_found = 1;
  SELECT w.wait_id, w.student_id INTO v_wait_id, v_next_student
  FROM waitlist w
  WHERE w.course_id = p_course
    AND NOT EXISTS (
      SELECT 1 FROM enrollment e
      WHERE e.student_id = w.student_id
        AND e.course_id = p_course
        AND e.status = 'enrolled'
    )
  ORDER BY w.priority ASC, w.join_time ASC, w.wait_id ASC
  LIMIT 1
  FOR UPDATE;

  -- 4) 有候补则同事务递补
  IF v_found = 1 THEN
    DELETE FROM waitlist WHERE wait_id = v_wait_id;
    UPDATE course_stats
    SET waitlist_count = GREATEST(waitlist_count - 1, 0)
    WHERE course_id = p_course;

    SET v_next_enroll_id = NULL;
    SET v_found = 1;
    SELECT enroll_id INTO v_next_enroll_id
    FROM enrollment
    WHERE student_id = v_next_student AND course_id = p_course
    FOR UPDATE;

    IF v_found = 1 THEN
      -- 曾经退过课，复用原行
      UPDATE enrollment
      SET status = 'enrolled', score = NULL, enroll_time = NOW()
      WHERE enroll_id = v_next_enroll_id;
    ELSE
      INSERT INTO enrollment (student_id, course_id, enroll_time, status, score)
      VALUES (v_next_student, p_course, NOW(), 'enrolled', NULL);
    END IF;

    -- 名额从退课者转给递补者，净变化为 0
    UPDATE course_stats
    SET enrolled_count = enrolled_count + 1
    WHERE course_id = p_course;
  END IF;

  COMMIT;
END//

-- ------------------------------------------------------------
-- sp_waitlist(p_student, p_course, p_priority)
-- 加入候补：已选过该课拒绝；同一学生对同一课程只能候补一次
-- ------------------------------------------------------------
CREATE PROCEDURE sp_waitlist(IN p_student CHAR(10), IN p_course INT, IN p_priority INT)
proc: BEGIN
  DECLARE v_student          CHAR(10)     DEFAULT NULL;
  DECLARE v_capacity         INT          DEFAULT NULL;
  DECLARE v_enroll_status    VARCHAR(10)  DEFAULT NULL;
  DECLARE v_wait_id          BIGINT       DEFAULT NULL;
  DECLARE v_priority         INT          DEFAULT 1;
  DECLARE v_found            TINYINT      DEFAULT 1;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_found = 0;

  -- 优先级为空按默认 1；小于 1 拒绝
  IF p_priority IS NULL THEN
    SET v_priority = 1;
  ELSE
    SET v_priority = p_priority;
  END IF;
  IF v_priority < 1 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '优先级必须为大于等于 1 的整数';
  END IF;

  START TRANSACTION;

  SET v_found = 1;
  SELECT student_id INTO v_student
  FROM student WHERE student_id = p_student
  FOR UPDATE;
  IF v_found = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '学生不存在';
  END IF;

  SET v_found = 1;
  SELECT capacity INTO v_capacity
  FROM course WHERE course_id = p_course;
  IF v_found = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '课程不存在';
  END IF;

  INSERT IGNORE INTO course_stats (course_id, enrolled_count, waitlist_count)
  VALUES (p_course, 0, 0);

  -- 已选过该课的学生不能进候补（关键词：已选过）
  SET v_found = 1;
  SELECT status INTO v_enroll_status
  FROM enrollment
  WHERE student_id = p_student AND course_id = p_course
  FOR UPDATE;
  IF v_found = 1 AND v_enroll_status = 'enrolled' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '已选过该课程，不能加入候补';
  END IF;

  -- 同一学生对同一课程只能候补一次
  SET v_found = 1;
  SELECT wait_id INTO v_wait_id
  FROM waitlist
  WHERE student_id = p_student AND course_id = p_course
  FOR UPDATE;
  IF v_found = 1 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '已在候补队列中';
  END IF;

  INSERT INTO waitlist (student_id, course_id, join_time, priority)
  VALUES (p_student, p_course, NOW(), v_priority);

  UPDATE course_stats
  SET waitlist_count = waitlist_count + 1
  WHERE course_id = p_course;

  COMMIT;
END//

DELIMITER ;

-- ------------------------------------------------------------
-- 视图 v_hot_courses：热门课程实时排名
-- 必备列：course_id / course_name / enrolled_count / hot_rank
-- hot_rank 用窗口函数 RANK() 按已选人数降序；额外附候补/容量列便于展示
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW v_hot_courses AS
SELECT
  c.course_id,
  c.name            AS course_name,
  cs.enrolled_count AS enrolled_count,
  cs.waitlist_count AS waitlist_count,
  c.capacity        AS capacity,
  RANK() OVER (ORDER BY cs.enrolled_count DESC) AS hot_rank
FROM course c
JOIN course_stats cs ON cs.course_id = c.course_id;

-- 接口创建结果自检
SELECT ROUTINE_NAME AS procedure_name
FROM information_schema.ROUTINES
WHERE ROUTINE_SCHEMA = 'course_selection' AND ROUTINE_TYPE = 'PROCEDURE'
ORDER BY ROUTINE_NAME;
