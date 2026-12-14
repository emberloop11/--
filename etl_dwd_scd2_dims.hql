-- =============================================================================
-- SCD2 缓慢变化维纯 Hive 实现（不依赖 ACID 事务表与 MERGE 语法，Hive 2/3 通用）
--
-- 算法（每日批，全量快照驱动，整表 INSERT OVERWRITE）：
--   stage      : ODS 当日全量快照 + 可变属性 row_hash
--   cur        : 拉链表中 current_flag=1 的当前版本
--   changed    : 主键匹配但 row_hash 不一致 -> 关旧版、开新版
--   new_key    : 快照有、拉链无 -> 直接开新版
-- 输出三段 UNION ALL：
--   ① 未变更主键的全部历史/当前行原样保留
--   ② 变更主键的旧当前行：end_date=业务日期前一天，current_flag=0
--   ③ 变更/新增主键的新版本：start_date=业务日期，end_date=9999-12-31，current_flag=1
-- 约定：必须传具体业务日期，不支持 ALL；首次运行拉链表为空时自动初始化全部版本
-- 执行： hive --hivevar biz_date=2026-12-14 -f sql/02_dwd/etl_dwd_scd2_dims.hql
-- =============================================================================

SET hive.exec.dynamic.partition=true;
SET hive.auto.convert.join=true;

-- ----------------------------------------------------------------------------
-- 一、客户拉链维 dwd_dim_customer（跟踪 city）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dwd_dim_customer
-- ① 未变更客户：原有拉链行原样保留
SELECT
    h.customer_id, h.city, h.signup_date, h.row_hash,
    h.start_date, h.end_date, h.current_flag
FROM retail_dw.dwd_dim_customer h
LEFT JOIN (
    SELECT s.customer_id
    FROM (
        SELECT TRIM(customer_id) AS customer_id,
               TRIM(city)        AS city,
               TO_DATE(NULLIF(TRIM(signup_date), '')) AS signup_date,
               MD5(COALESCE(TRIM(city), '')) AS row_hash
        FROM retail_dw.ods_customers
        WHERE NULLIF(TRIM(customer_id), '') IS NOT NULL
    ) s
    JOIN retail_dw.dwd_dim_customer c
      ON s.customer_id = c.customer_id AND c.current_flag = 1
    WHERE s.row_hash <> c.row_hash
) changed ON h.customer_id = changed.customer_id
WHERE changed.customer_id IS NULL

UNION ALL
-- ② 变更客户：关闭旧当前版本
SELECT
    c.customer_id, c.city, c.signup_date, c.row_hash,
    c.start_date,
    DATE_SUB(TO_DATE('${hivevar:biz_date}'), 1) AS end_date,
    0 AS current_flag
FROM retail_dw.dwd_dim_customer c
JOIN (
    SELECT s.customer_id, s.row_hash
    FROM (
        SELECT TRIM(customer_id) AS customer_id, TRIM(city) AS city,
               MD5(COALESCE(TRIM(city), '')) AS row_hash
        FROM retail_dw.ods_customers
        WHERE NULLIF(TRIM(customer_id), '') IS NOT NULL
    ) s
    JOIN retail_dw.dwd_dim_customer cc
      ON s.customer_id = cc.customer_id AND cc.current_flag = 1
    WHERE s.row_hash <> cc.row_hash
) changed ON c.customer_id = changed.customer_id
WHERE c.current_flag = 1

UNION ALL
-- ③ 变更 + 新增客户：打开新版本
SELECT
    s.customer_id, s.city, s.signup_date, s.row_hash,
    TO_DATE('${hivevar:biz_date}') AS start_date,
    TO_DATE('9999-12-31')           AS end_date,
    1 AS current_flag
FROM (
    SELECT TRIM(customer_id) AS customer_id,
           TRIM(city)        AS city,
           TO_DATE(NULLIF(TRIM(signup_date), '')) AS signup_date,
           MD5(COALESCE(TRIM(city), '')) AS row_hash
    FROM retail_dw.ods_customers
    WHERE NULLIF(TRIM(customer_id), '') IS NOT NULL
) s
LEFT JOIN retail_dw.dwd_dim_customer c
  ON s.customer_id = c.customer_id AND c.current_flag = 1
WHERE c.customer_id IS NULL
   OR s.row_hash <> c.row_hash;

-- ----------------------------------------------------------------------------
-- 二、商品拉链维 dwd_dim_product（跟踪 price，同时覆盖类目/供应商变更）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dwd_dim_product
-- ① 未变更商品：原样保留
SELECT
    h.product_id, h.category_id, h.supplier_id, h.price, h.row_hash,
    h.start_date, h.end_date, h.current_flag
FROM retail_dw.dwd_dim_product h
LEFT JOIN (
    SELECT s.product_id
    FROM (
        SELECT TRIM(product_id)  AS product_id,
               TRIM(category_id) AS category_id,
               TRIM(supplier_id) AS supplier_id,
               CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) AS price,
               MD5(CONCAT_WS('|',
                   COALESCE(TRIM(category_id), ''),
                   COALESCE(TRIM(supplier_id), ''),
                   COALESCE(CAST(CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) AS STRING), ''))) AS row_hash
        FROM retail_dw.ods_products
        WHERE NULLIF(TRIM(product_id), '') IS NOT NULL
          AND CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) > 0
    ) s
    JOIN retail_dw.dwd_dim_product p
      ON s.product_id = p.product_id AND p.current_flag = 1
    WHERE s.row_hash <> p.row_hash
) changed ON h.product_id = changed.product_id
WHERE changed.product_id IS NULL

UNION ALL
-- ② 变更商品：关闭旧版本
SELECT
    p.product_id, p.category_id, p.supplier_id, p.price, p.row_hash,
    p.start_date,
    DATE_SUB(TO_DATE('${hivevar:biz_date}'), 1) AS end_date,
    0 AS current_flag
FROM retail_dw.dwd_dim_product p
JOIN (
    SELECT s.product_id, s.row_hash
    FROM (
        SELECT TRIM(product_id) AS product_id,
               MD5(CONCAT_WS('|',
                   COALESCE(TRIM(category_id), ''),
                   COALESCE(TRIM(supplier_id), ''),
                   COALESCE(CAST(CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) AS STRING), ''))) AS row_hash
        FROM retail_dw.ods_products
        WHERE NULLIF(TRIM(product_id), '') IS NOT NULL
          AND CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) > 0
    ) s
    JOIN retail_dw.dwd_dim_product pp
      ON s.product_id = pp.product_id AND pp.current_flag = 1
    WHERE s.row_hash <> pp.row_hash
) changed ON p.product_id = changed.product_id
WHERE p.current_flag = 1

UNION ALL
-- ③ 变更 + 新增商品：打开新版本
SELECT
    s.product_id, s.category_id, s.supplier_id, s.price, s.row_hash,
    TO_DATE('${hivevar:biz_date}') AS start_date,
    TO_DATE('9999-12-31')           AS end_date,
    1 AS current_flag
FROM (
    SELECT TRIM(product_id)  AS product_id,
           TRIM(category_id) AS category_id,
           TRIM(supplier_id) AS supplier_id,
           CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) AS price,
           MD5(CONCAT_WS('|',
               COALESCE(TRIM(category_id), ''),
               COALESCE(TRIM(supplier_id), ''),
               COALESCE(CAST(CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) AS STRING), ''))) AS row_hash
    FROM retail_dw.ods_products
    WHERE NULLIF(TRIM(product_id), '') IS NOT NULL
      AND CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) > 0
) s
LEFT JOIN retail_dw.dwd_dim_product p
  ON s.product_id = p.product_id AND p.current_flag = 1
WHERE p.product_id IS NULL
   OR s.row_hash <> p.row_hash;

-- ----------------------------------------------------------------------------
-- 拉链表自检（执行后手工跑）：
--   1. 当前版本唯一：每个主键 current_flag=1 必须只有 1 行
--   2. 区间连续：同一主键相邻版本 end_date+1 = 下一版本 start_date
-- ----------------------------------------------------------------------------
-- SELECT customer_id, COUNT(*) FROM retail_dw.dwd_dim_customer
-- WHERE current_flag = 1 GROUP BY customer_id HAVING COUNT(*) > 1;
-- SELECT product_id,  COUNT(*) FROM retail_dw.dwd_dim_product
-- WHERE current_flag = 1 GROUP BY product_id  HAVING COUNT(*) > 1;
