-- ============================================================
-- 选课与排课系统  01-schema.sql  （建库建表）
-- 适用环境：MySQL 8.0.16+（CHECK 约束真正生效）  字符集 utf8mb4
--
-- 说明：
--   1) 本脚本可重复执行：先按外键逆序 DROP TABLE，再重新建表。
--   2) 重复执行会清空全部业务数据，只用于开发/测试阶段重建。
--   3) 表名、字段名均为自行设计；业务信息项与规则
--      均在下方约束中落地（对应关系见 docs/02-关系模式与规范化.md）。
--   4) 三个核心存储过程（sp_enroll / sp_drop / sp_waitlist）与视图
--      v_hot_courses 在 04-procedures.sql 中实现。
-- ============================================================
SET NAMES utf8mb4;

CREATE DATABASE IF NOT EXISTS course_selection
  DEFAULT CHARACTER SET utf8mb4
  DEFAULT COLLATE utf8mb4_0900_ai_ci;
USE course_selection;

SET FOREIGN_KEY_CHECKS = 0;
DROP TABLE IF EXISTS waitlist;
DROP TABLE IF EXISTS prerequisite;
DROP TABLE IF EXISTS enrollment;
DROP TABLE IF EXISTS schedule;
DROP TABLE IF EXISTS course_stats;
DROP TABLE IF EXISTS course;
DROP TABLE IF EXISTS timeslot;
DROP TABLE IF EXISTS classroom;
DROP TABLE IF EXISTS teacher;
DROP TABLE IF EXISTS student;
DROP TABLE IF EXISTS dept;
SET FOREIGN_KEY_CHECKS = 1;

-- ------------------------------------------------------------
-- 1. 院系：院系名称不得为空、全校唯一
-- ------------------------------------------------------------
CREATE TABLE dept (
  dept_id INT          NOT NULL AUTO_INCREMENT COMMENT '院系编号（代理主键）',
  name    VARCHAR(50)  NOT NULL                COMMENT '院系名称，全校唯一',
  PRIMARY KEY (dept_id),
  UNIQUE KEY uk_dept_name (name)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='院系';

-- ------------------------------------------------------------
-- 2. 学生：学号 10 位定长数字、主键；姓名非空；所属院系必须存在
--    （10 位定长由 CHAR(10) 保证，数字由 CHECK + REGEXP 保证）
-- ------------------------------------------------------------
CREATE TABLE student (
  student_id CHAR(10)    NOT NULL COMMENT '学号，10 位定长数字（不足前面补零）',
  name       VARCHAR(50) NOT NULL COMMENT '姓名',
  dept_id    INT         NOT NULL COMMENT '所属院系',
  grade      SMALLINT    NOT NULL COMMENT '年级（入学年份）',
  PRIMARY KEY (student_id),
  KEY idx_student_dept (dept_id),
  CONSTRAINT fk_student_dept FOREIGN KEY (dept_id) REFERENCES dept (dept_id),
  CONSTRAINT chk_student_id_format CHECK (student_id REGEXP '^[0-9]{10}$')
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='学生';

-- ------------------------------------------------------------
-- 3. 教师：职称只能取 助教/讲师/副教授/教授；所属院系必须存在
-- ------------------------------------------------------------
CREATE TABLE teacher (
  teacher_id INT         NOT NULL AUTO_INCREMENT COMMENT '教师编号',
  name       VARCHAR(50) NOT NULL                COMMENT '姓名',
  dept_id    INT         NOT NULL                COMMENT '所属院系',
  title      VARCHAR(20) NOT NULL                COMMENT '职称：助教/讲师/副教授/教授',
  PRIMARY KEY (teacher_id),
  KEY idx_teacher_dept (dept_id),
  CONSTRAINT fk_teacher_dept FOREIGN KEY (dept_id) REFERENCES dept (dept_id),
  CONSTRAINT chk_teacher_title CHECK (title IN ('助教', '讲师', '副教授', '教授'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='教师';

-- ------------------------------------------------------------
-- 4. 课程：学分、容量必须为正数；主讲教师与开课院系必须存在
-- ------------------------------------------------------------
CREATE TABLE course (
  course_id  INT           NOT NULL AUTO_INCREMENT COMMENT '课程编号',
  name       VARCHAR(100)  NOT NULL                COMMENT '课程名称',
  credits    DECIMAL(3,1)  NOT NULL                COMMENT '学分，> 0',
  capacity   INT           NOT NULL                COMMENT '容量，> 0',
  teacher_id INT           NOT NULL                COMMENT '主讲教师（课程表冗余，决定排课默认授课教师）',
  dept_id    INT           NOT NULL                COMMENT '开课院系',
  PRIMARY KEY (course_id),
  KEY idx_course_teacher (teacher_id),
  KEY idx_course_dept (dept_id),
  CONSTRAINT fk_course_teacher FOREIGN KEY (teacher_id) REFERENCES teacher (teacher_id),
  CONSTRAINT fk_course_dept FOREIGN KEY (dept_id) REFERENCES dept (dept_id),
  CONSTRAINT chk_course_credits CHECK (credits > 0),
  CONSTRAINT chk_course_capacity CHECK (capacity > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='课程';

-- ------------------------------------------------------------
-- 5. 教室：座位数必须为正数
-- ------------------------------------------------------------
CREATE TABLE classroom (
  room_id  INT         NOT NULL AUTO_INCREMENT COMMENT '教室编号',
  building VARCHAR(30) NOT NULL                COMMENT '教学楼',
  capacity INT         NOT NULL                COMMENT '座位数，> 0',
  PRIMARY KEY (room_id),
  CONSTRAINT chk_classroom_capacity CHECK (capacity > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='教室';

-- ------------------------------------------------------------
-- 6. 时间段：星期 1—7；结束时间必须晚于开始时间
-- ------------------------------------------------------------
CREATE TABLE timeslot (
  slot_id     INT       NOT NULL AUTO_INCREMENT COMMENT '时间段编号',
  day_of_week TINYINT   NOT NULL                COMMENT '星期几（1=周一 … 7=周日）',
  start_time  TIME      NOT NULL                COMMENT '开始时间',
  end_time    TIME      NOT NULL                COMMENT '结束时间',
  PRIMARY KEY (slot_id),
  CONSTRAINT chk_timeslot_day CHECK (day_of_week BETWEEN 1 AND 7),
  CONSTRAINT chk_timeslot_time CHECK (end_time > start_time)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='时间段';

-- ------------------------------------------------------------
-- 7. 排课：课程 × 教室 × 时间段 的三元联系
--    teacher_id 为冗余列（取课程主讲教师），目的：
--      用三条 UNIQUE 约束在数据库层同时防住三类冲突：
--      (room_id, slot_id)    同一教室同一时间段只能排一门课
--      (course_id, slot_id)  同一课程同一时间段只能排一个班次
--      (teacher_id, slot_id) 同一教师同一时间段只能教一门课
--    冗余教师与课程主讲教师的一致性由 05-triggers.sql 的触发器兜底。
-- ------------------------------------------------------------
CREATE TABLE schedule (
  schedule_id INT NOT NULL AUTO_INCREMENT COMMENT '排课编号',
  course_id   INT NOT NULL                COMMENT '课程',
  room_id     INT NOT NULL                COMMENT '教室',
  slot_id     INT NOT NULL                COMMENT '时间段',
  teacher_id  INT NOT NULL                COMMENT '授课教师（冗余，默认=课程主讲教师，用于教师冲突唯一约束）',
  PRIMARY KEY (schedule_id),
  UNIQUE KEY uk_schedule_room_slot (room_id, slot_id),
  UNIQUE KEY uk_schedule_course_slot (course_id, slot_id),
  UNIQUE KEY uk_schedule_teacher_slot (teacher_id, slot_id),
  KEY idx_schedule_course (course_id),
  KEY idx_schedule_slot (slot_id),
  KEY idx_schedule_teacher (teacher_id),
  CONSTRAINT fk_schedule_course FOREIGN KEY (course_id) REFERENCES course (course_id),
  CONSTRAINT fk_schedule_room FOREIGN KEY (room_id) REFERENCES classroom (room_id),
  CONSTRAINT fk_schedule_slot FOREIGN KEY (slot_id) REFERENCES timeslot (slot_id),
  CONSTRAINT fk_schedule_teacher FOREIGN KEY (teacher_id) REFERENCES teacher (teacher_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='排课（课程安排）';

-- ------------------------------------------------------------
-- 8. 选课记录：学生 ↔ 课程 M:N 带属性（选课时间、状态、成绩）
--    * 代理主键 enroll_id + UNIQUE(student_id, course_id)：
--      同一学生对同一课程最多一条记录，从约束层守住"不重复选"红线。
--    * 退课不删行，只把 status 改为 dropped；重新选课时把同一行
--      改回 enrolled 并刷新选课时间（不保留多行历史，见设计论证）。
--    * 成绩允许为空；录入时必须在 0—100。
-- ------------------------------------------------------------
CREATE TABLE enrollment (
  enroll_id   BIGINT       NOT NULL AUTO_INCREMENT COMMENT '选课记录编号（代理主键）',
  student_id  CHAR(10)     NOT NULL                COMMENT '学生',
  course_id   INT          NOT NULL                COMMENT '课程',
  enroll_time DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '选课时间',
  status      VARCHAR(10)  NOT NULL DEFAULT 'enrolled' COMMENT '状态：enrolled=已选，dropped=已退',
  score       DECIMAL(5,2) NULL                    COMMENT '成绩 0—100，未录入为 NULL',
  PRIMARY KEY (enroll_id),
  UNIQUE KEY uk_enrollment_student_course (student_id, course_id),
  KEY idx_enrollment_course_status (course_id, status),
  CONSTRAINT fk_enrollment_student FOREIGN KEY (student_id) REFERENCES student (student_id),
  CONSTRAINT fk_enrollment_course FOREIGN KEY (course_id) REFERENCES course (course_id),
  CONSTRAINT chk_enrollment_status CHECK (status IN ('enrolled', 'dropped')),
  CONSTRAINT chk_enrollment_score CHECK (score IS NULL OR (score >= 0 AND score <= 100))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='选课记录';

-- ------------------------------------------------------------
-- 9. 先修关系：课程自反 M:N；不能以自己为先修；同一对不得重复
-- ------------------------------------------------------------
CREATE TABLE prerequisite (
  course_id INT NOT NULL COMMENT '目标课程',
  prereq_id INT NOT NULL COMMENT '必须先修完的课程',
  PRIMARY KEY (course_id, prereq_id),
  KEY idx_prereq_prereq (prereq_id),
  CONSTRAINT fk_prereq_course FOREIGN KEY (course_id) REFERENCES course (course_id),
  CONSTRAINT fk_prereq_prereq FOREIGN KEY (prereq_id) REFERENCES course (course_id),
  CONSTRAINT chk_prereq_not_self CHECK (course_id <> prereq_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='先修关系';

-- ------------------------------------------------------------
-- 10. 候补队列：同一学生对同一课程最多候补一次
--     priority 数值越小优先级越高，默认 1；递补排序：
--     priority ASC, join_time ASC, wait_id ASC（先来先得、不允许插队）
-- ------------------------------------------------------------
CREATE TABLE waitlist (
  wait_id    BIGINT   NOT NULL AUTO_INCREMENT COMMENT '候补编号',
  student_id CHAR(10) NOT NULL                COMMENT '学生',
  course_id  INT      NOT NULL                COMMENT '课程',
  join_time  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '加入候补时间',
  priority   INT      NOT NULL DEFAULT 1      COMMENT '优先级（数字越小越优先，默认 1）',
  PRIMARY KEY (wait_id),
  UNIQUE KEY uk_waitlist_student_course (student_id, course_id),
  KEY idx_waitlist_queue (course_id, priority, join_time, wait_id),
  CONSTRAINT fk_waitlist_student FOREIGN KEY (student_id) REFERENCES student (student_id),
  CONSTRAINT fk_waitlist_course FOREIGN KEY (course_id) REFERENCES course (course_id),
  CONSTRAINT chk_waitlist_priority CHECK (priority >= 1)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='候补队列';

-- ------------------------------------------------------------
-- 11. 课程统计（反规范化计数表，与 course 一对一）
--     enrolled_count = 选课明细中 status='enrolled' 的行数
--     waitlist_count = 候补明细行数
--     计数与明细必须在选课/退课/候补的同一事务内保持一致；
--     对账 SQL 与修复方法见 docs/04-索引设计说明.md 与实验日志。
-- ------------------------------------------------------------
CREATE TABLE course_stats (
  course_id      INT NOT NULL COMMENT '课程（一对一）',
  enrolled_count INT NOT NULL DEFAULT 0 COMMENT '已选人数（状态为 enrolled 的记录数）',
  waitlist_count INT NOT NULL DEFAULT 0 COMMENT '候补人数（候补队列行数）',
  PRIMARY KEY (course_id),
  CONSTRAINT fk_stats_course FOREIGN KEY (course_id) REFERENCES course (course_id),
  CONSTRAINT chk_stats_enrolled CHECK (enrolled_count >= 0),
  CONSTRAINT chk_stats_waitlist CHECK (waitlist_count >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='课程统计（冗余计数表）';
