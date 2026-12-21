CREATE DATABASE IF NOT EXISTS raw_mariadb;

CREATE TABLE raw_mariadb.loans (
  id Int32,
  customer_id Int32,
  amount Decimal(10, 2),
  status String,
  __op LowCardinality(String),
  __source_ts_ms UInt64,
  is_deleted UInt8 MATERIALIZED if(__op = 'd', 1, 0)
)
ENGINE = ReplacingMergeTree(__source_ts_ms, is_deleted)
ORDER BY id;

-- 2. Kafka Engine table, which reads from Kafka topic and keeps all events (INSERT, UPDATE, DELETE)
CREATE TABLE raw_mariadb.loans_kafka_queue (
  id Int32,
  customer_id Int32,
  amount Decimal(10, 2),
  status String,
  __op String,
  __source_ts_ms UInt64
)
ENGINE = Kafka
SETTINGS
  kafka_broker_list = '10.10.1.20:9092',
  kafka_topic_list = 'mariadb_src.fintech_db.loans',
  kafka_group_name = 'clickhouse_mariadb_loans_cg',
  kafka_format = 'JSONEachRow',
  kafka_handle_error_mode = 'stream';

-- 3. Materialized View, mis liigutab read automaatselt järjekorrast sihttabelisse
CREATE MATERIALIZED VIEW raw_mariadb.loans_mv TO raw_mariadb.loans AS
SELECT
  id,
  customer_id,
  amount,
  status,
  __op,
  __source_ts_ms
FROM raw_mariadb.loans_kafka_queue;

-- ==========================================
-- 1. employees (PK: emp_no)
-- ==========================================
CREATE TABLE IF NOT EXISTS raw_mariadb.employees (
  emp_no Int32,
  birth_date Date,
  first_name String,
  last_name String,
  gender LowCardinality(String),
  hire_date Date,
  __op LowCardinality(String),
  __source_ts_ms UInt64,
  is_deleted UInt8 MATERIALIZED if(__op = 'd', 1, 0)
)
ENGINE = ReplacingMergeTree(__source_ts_ms, is_deleted)
ORDER BY emp_no;

CREATE TABLE IF NOT EXISTS raw_mariadb.employees_kafka_queue (
  emp_no Int32,
  birth_date String,
  first_name String,
  last_name String,
  gender String,
  hire_date String,
  __op String,
  __source_ts_ms UInt64
)
ENGINE = Kafka
SETTINGS
  kafka_broker_list = '10.10.1.20:9092',
  kafka_topic_list = 'mariadb_src.employees.employees',
  kafka_group_name = 'clickhouse_mariadb_employees_cg',
  kafka_format = 'JSONEachRow',
  kafka_handle_error_mode = 'stream';

CREATE MATERIALIZED VIEW IF NOT EXISTS raw_mariadb.employees_mv TO raw_mariadb.employees AS
SELECT
  emp_no,
  toDateOrZero(birth_date) AS birth_date,
  first_name,
  last_name,
  gender,
  toDateOrZero(hire_date) AS hire_date,
  __op,
  __source_ts_ms
FROM raw_mariadb.employees_kafka_queue;

-- ==========================================
-- 2. departments (PK: dept_no)
-- ==========================================
CREATE TABLE IF NOT EXISTS raw_mariadb.departments (
  dept_no String,
  dept_name String,
  __op LowCardinality(String),
  __source_ts_ms UInt64,
  is_deleted UInt8 MATERIALIZED if(__op = 'd', 1, 0)
)
ENGINE = ReplacingMergeTree(__source_ts_ms, is_deleted)
ORDER BY dept_no;

CREATE TABLE IF NOT EXISTS raw_mariadb.departments_kafka_queue (
  dept_no String,
  dept_name String,
  __op String,
  __source_ts_ms UInt64
)
ENGINE = Kafka
SETTINGS
  kafka_broker_list = '10.10.1.20:9092',
  kafka_topic_list = 'mariadb_src.employees.departments',
  kafka_group_name = 'clickhouse_mariadb_departments_cg',
  kafka_format = 'JSONEachRow',
  kafka_handle_error_mode = 'stream';

CREATE MATERIALIZED VIEW IF NOT EXISTS raw_mariadb.departments_mv TO raw_mariadb.departments AS
SELECT
  dept_no,
  dept_name,
  __op,
  __source_ts_ms
FROM raw_mariadb.departments_kafka_queue;

-- ==========================================
-- 3. dept_emp (PK: emp_no, dept_no)
-- ==========================================
CREATE TABLE IF NOT EXISTS raw_mariadb.dept_emp (
  emp_no Int32,
  dept_no String,
  from_date Date,
  to_date Date,
  __op LowCardinality(String),
  __source_ts_ms UInt64,
  is_deleted UInt8 MATERIALIZED if(__op = 'd', 1, 0)
)
ENGINE = ReplacingMergeTree(__source_ts_ms, is_deleted)
ORDER BY (emp_no, dept_no);

CREATE TABLE IF NOT EXISTS raw_mariadb.dept_emp_kafka_queue (
  emp_no Int32,
  dept_no String,
  from_date String,
  to_date String,
  __op String,
  __source_ts_ms UInt64
)
ENGINE = Kafka
SETTINGS
  kafka_broker_list = '10.10.1.20:9092',
  kafka_topic_list = 'mariadb_src.employees.dept_emp',
  kafka_group_name = 'clickhouse_mariadb_dept_emp_cg',
  kafka_format = 'JSONEachRow',
  kafka_handle_error_mode = 'stream';

CREATE MATERIALIZED VIEW IF NOT EXISTS raw_mariadb.dept_emp_mv TO raw_mariadb.dept_emp AS
SELECT
  emp_no,
  dept_no,
  toDateOrZero(from_date) AS from_date,
  toDateOrZero(to_date) AS to_date,
  __op,
  __source_ts_ms
FROM raw_mariadb.dept_emp_kafka_queue;

-- ==========================================
-- 4. dept_manager (PK: emp_no, dept_no)
-- ==========================================
CREATE TABLE IF NOT EXISTS raw_mariadb.dept_manager (
  emp_no Int32,
  dept_no String,
  from_date Date,
  to_date Date,
  __op LowCardinality(String),
  __source_ts_ms UInt64,
  is_deleted UInt8 MATERIALIZED if(__op = 'd', 1, 0)
)
ENGINE = ReplacingMergeTree(__source_ts_ms, is_deleted)
ORDER BY (emp_no, dept_no);

CREATE TABLE IF NOT EXISTS raw_mariadb.dept_manager_kafka_queue (
  emp_no Int32,
  dept_no String,
  from_date String,
  to_date String,
  __op String,
  __source_ts_ms UInt64
)
ENGINE = Kafka
SETTINGS
  kafka_broker_list = '10.10.1.20:9092',
  kafka_topic_list = 'mariadb_src.employees.dept_manager',
  kafka_group_name = 'clickhouse_mariadb_dept_manager_cg',
  kafka_format = 'JSONEachRow',
  kafka_handle_error_mode = 'stream';

CREATE MATERIALIZED VIEW IF NOT EXISTS raw_mariadb.dept_manager_mv TO raw_mariadb.dept_manager AS
SELECT
  emp_no,
  dept_no,
  toDateOrZero(from_date) AS from_date,
  toDateOrZero(to_date) AS to_date,
  __op,
  __source_ts_ms
FROM raw_mariadb.dept_manager_kafka_queue;

-- ==========================================
-- 5. titles (PK: emp_no, title, from_date)
-- ==========================================
CREATE TABLE IF NOT EXISTS raw_mariadb.titles (
  emp_no Int32,
  title String,
  from_date Date,
  to_date Nullable(Date),
  __op LowCardinality(String),
  __source_ts_ms UInt64,
  is_deleted UInt8 MATERIALIZED if(__op = 'd', 1, 0)
)
ENGINE = ReplacingMergeTree(__source_ts_ms, is_deleted)
ORDER BY (emp_no, title, from_date);

CREATE TABLE IF NOT EXISTS raw_mariadb.titles_kafka_queue (
  emp_no Int32,
  title String,
  from_date String,
  to_date Nullable(String),
  __op String,
  __source_ts_ms UInt64
)
ENGINE = Kafka
SETTINGS
  kafka_broker_list = '10.10.1.20:9092',
  kafka_topic_list = 'mariadb_src.employees.titles',
  kafka_group_name = 'clickhouse_mariadb_titles_cg',
  kafka_format = 'JSONEachRow',
  kafka_handle_error_mode = 'stream';

CREATE MATERIALIZED VIEW IF NOT EXISTS raw_mariadb.titles_mv TO raw_mariadb.titles AS
SELECT
  emp_no,
  title,
  toDateOrZero(from_date) AS from_date,
  if(to_date IS NULL OR to_date = '', NULL, toDateOrZero(to_date)) AS to_date,
  __op,
  __source_ts_ms
FROM raw_mariadb.titles_kafka_queue;

-- ==========================================
-- 6. salaries (PK: emp_no, from_date)
-- ==========================================
CREATE TABLE IF NOT EXISTS raw_mariadb.salaries (
  emp_no Int32,
  salary Int32,
  from_date Date,
  to_date Date,
  __op LowCardinality(String),
  __source_ts_ms UInt64,
  is_deleted UInt8 MATERIALIZED if(__op = 'd', 1, 0)
)
ENGINE = ReplacingMergeTree(__source_ts_ms, is_deleted)
ORDER BY (emp_no, from_date);

CREATE TABLE IF NOT EXISTS raw_mariadb.salaries_kafka_queue (
  emp_no Int32,
  salary Int32,
  from_date String,
  to_date String,
  __op String,
  __source_ts_ms UInt64
)
ENGINE = Kafka
SETTINGS
  kafka_broker_list = '10.10.1.20:9092',
  kafka_topic_list = 'mariadb_src.employees.salaries',
  kafka_group_name = 'clickhouse_mariadb_salaries_cg',
  kafka_format = 'JSONEachRow',
  kafka_handle_error_mode = 'stream';

CREATE MATERIALIZED VIEW IF NOT EXISTS raw_mariadb.salaries_mv TO raw_mariadb.salaries AS
SELECT
  emp_no,
  salary,
  toDateOrZero(from_date) AS from_date,
  toDateOrZero(to_date) AS to_date,
  __op,
  __source_ts_ms
FROM raw_mariadb.salaries_kafka_queue;