-- =============================================================================
-- DWD 事实层清洗与加载（纯 Hive SQL）
-- 清洗规则：
--   R1 主键去重：各表按主键 ROW_NUMBER 取 1 条，防止上游重复抽取
--   R2 空值处理：空字符串统一转 NULL；关键字段(主键/外键/日期)为 NULL 的记录剔除
--   R3 金额/数量合法性：qty>0、price>0、amount>0、refund>0，非法值剔除
--   R4 类型转换：STRING -> DATE/BIGINT/DECIMAL，转换失败为 NULL 的记录在 R2 剔除
--   R5 代理日期：payments/returns 表无日期字段，统一代理为订单下单日期并在注释标明
-- 增量：按 ${biz_date} 单日跑；biz_date=ALL 时全量重跑
-- 执行： hive --hivevar biz_date=2026-12-14 -f sql/02_dwd/etl_dwd_facts.hql
-- =============================================================================

SET hive.exec.dynamic.partition=true;
SET hive.exec.dynamic.partition.mode=nonstrict;
SET hive.exec.max.dynamic.partitions=2000;
SET hive.exec.max.dynamic.partitions.pernode=1000;
SET hive.auto.convert.join=true;
SET mapjoin.smalltable.filesize=67108864;

-- ----------------------------------------------------------------------------
-- 一、SCD1 小维度全量覆盖加载
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dwd_dim_store
SELECT store_id, city
FROM (
    SELECT TRIM(store_id) AS store_id, TRIM(city) AS city,
           ROW_NUMBER() OVER (PARTITION BY TRIM(store_id) ORDER BY TRIM(city)) AS rn
    FROM retail_dw.ods_stores
    WHERE NULLIF(TRIM(store_id), '') IS NOT NULL
) t WHERE rn = 1;

INSERT OVERWRITE TABLE retail_dw.dwd_dim_category
SELECT category_id, category_name
FROM (
    SELECT TRIM(category_id) AS category_id, TRIM(category_name) AS category_name,
           ROW_NUMBER() OVER (PARTITION BY TRIM(category_id) ORDER BY TRIM(category_name)) AS rn
    FROM retail_dw.ods_categories
    WHERE NULLIF(TRIM(category_id), '') IS NOT NULL
) t WHERE rn = 1;

INSERT OVERWRITE TABLE retail_dw.dwd_dim_supplier
SELECT supplier_id, country
FROM (
    SELECT TRIM(supplier_id) AS supplier_id, TRIM(country) AS country,
           ROW_NUMBER() OVER (PARTITION BY TRIM(supplier_id) ORDER BY TRIM(country)) AS rn
    FROM retail_dw.ods_suppliers
    WHERE NULLIF(TRIM(supplier_id), '') IS NOT NULL
) t WHERE rn = 1;

INSERT OVERWRITE TABLE retail_dw.dwd_dim_promotion
SELECT promotion_id, CAST(discount AS DECIMAL(18,2))
FROM (
    SELECT TRIM(promotion_id) AS promotion_id, TRIM(discount) AS discount,
           ROW_NUMBER() OVER (PARTITION BY TRIM(promotion_id) ORDER BY TRIM(discount)) AS rn
    FROM retail_dw.ods_promotions
    WHERE NULLIF(TRIM(promotion_id), '') IS NOT NULL
      AND CAST(NULLIF(TRIM(discount), '') AS DECIMAL(18,2)) BETWEEN 0 AND 100
) t WHERE rn = 1;

-- ----------------------------------------------------------------------------
-- 二、订单明细事实表（核心）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dwd_fact_order_item PARTITION (dt)
SELECT
    oi.order_item_id,
    o.order_id,
    o.customer_id,
    o.store_id,
    oi.product_id,
    p.category_id,
    p.supplier_id,
    o.promotion_id,
    oi.qty,
    oi.price                       AS unit_price,
    oi.qty * oi.price              AS gross_amount,
    COALESCE(pr.discount_pct, 0)   AS discount_pct,
    oi.qty * oi.price * (1 - COALESCE(pr.discount_pct, 0) / 100) AS net_amount,
    COALESCE(sh.is_cancelled, 0)   AS is_cancelled,
    CASE WHEN r.order_item_id IS NOT NULL THEN 1 ELSE 0 END AS is_returned,
    COALESCE(r.refund_amount, 0)   AS refund_amount,
    o.order_date,
    DATE_FORMAT(o.order_date, 'yyyy-MM-dd') AS dt
FROM (
    -- R1+R4：订单明细去重 + 类型转换
    SELECT order_item_id, order_id, product_id, qty, price
    FROM (
        SELECT
            TRIM(order_item_id) AS order_item_id,
            TRIM(order_id)      AS order_id,
            TRIM(product_id)    AS product_id,
            CAST(NULLIF(TRIM(qty), '')   AS BIGINT)        AS qty,
            CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) AS price,
            ROW_NUMBER() OVER (PARTITION BY TRIM(order_item_id) ORDER BY TRIM(order_id)) AS rn
        FROM retail_dw.ods_order_items
    ) d
    WHERE rn = 1
      AND order_item_id IS NOT NULL AND order_id IS NOT NULL AND product_id IS NOT NULL
      AND qty > 0 AND price > 0                       -- R3 非法数量/金额剔除
) oi
JOIN (
    -- 订单主表去重 + 日期转换（R2：关键字段为空剔除）
    SELECT order_id, customer_id, store_id, order_date, promotion_id
    FROM (
        SELECT
            TRIM(order_id)     AS order_id,
            TRIM(customer_id)  AS customer_id,
            TRIM(store_id)     AS store_id,
            TO_DATE(NULLIF(TRIM(order_date), '')) AS order_date,
            NULLIF(TRIM(promotion_id), '')        AS promotion_id,
            ROW_NUMBER() OVER (PARTITION BY TRIM(order_id) ORDER BY TRIM(order_date)) AS rn
        FROM retail_dw.ods_orders
    ) d
    WHERE rn = 1
      AND order_id IS NOT NULL AND customer_id IS NOT NULL
      AND store_id IS NOT NULL AND order_date IS NOT NULL
      AND ('${hivevar:biz_date}' = 'ALL' OR DATE_FORMAT(order_date, 'yyyy-MM-dd') = '${hivevar:biz_date}')
) o  ON oi.order_id = o.order_id
LEFT JOIN (
    SELECT product_id, category_id, supplier_id, price
    FROM (
        SELECT TRIM(product_id) AS product_id, TRIM(category_id) AS category_id,
               TRIM(supplier_id) AS supplier_id,
               CAST(NULLIF(TRIM(price), '') AS DECIMAL(18,2)) AS price,
               ROW_NUMBER() OVER (PARTITION BY TRIM(product_id) ORDER BY TRIM(category_id)) AS rn
        FROM retail_dw.ods_products
        WHERE NULLIF(TRIM(product_id), '') IS NOT NULL
    ) d WHERE rn = 1
) p  ON oi.product_id = p.product_id
LEFT JOIN (
    SELECT promotion_id, CAST(discount AS DECIMAL(5,2)) AS discount_pct
    FROM retail_dw.dwd_dim_promotion
) pr ON o.promotion_id = pr.promotion_id
LEFT JOIN (
    -- 物流取消标记：同一订单多行运单时，任一 CANCELLED 即视为取消
    SELECT order_id, MAX(CASE WHEN UPPER(TRIM(status)) = 'CANCELLED' THEN 1 ELSE 0 END) AS is_cancelled
    FROM retail_dw.ods_shipments
    WHERE NULLIF(TRIM(order_id), '') IS NOT NULL
    GROUP BY order_id
) sh ON o.order_id = sh.order_id
LEFT JOIN (
    -- 退款聚合到明细粒度（防御一单明细多笔退款）
    SELECT TRIM(order_item_id) AS order_item_id,
           SUM(CAST(NULLIF(TRIM(refund), '') AS DECIMAL(18,2))) AS refund_amount
    FROM retail_dw.ods_returns
    WHERE NULLIF(TRIM(order_item_id), '') IS NOT NULL
      AND CAST(NULLIF(TRIM(refund), '') AS DECIMAL(18,2)) > 0
    GROUP BY TRIM(order_item_id)
) r  ON oi.order_item_id = r.order_item_id;

-- ----------------------------------------------------------------------------
-- 三、支付事实表（R5 日期代理：关联订单取下单日期）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dwd_fact_payment PARTITION (dt)
SELECT
    pay.payment_id,
    pay.order_id,
    o.customer_id,
    o.store_id,
    pay.payment_amount,
    o.order_date AS pay_date,
    DATE_FORMAT(o.order_date, 'yyyy-MM-dd') AS dt
FROM (
    SELECT payment_id, order_id, payment_amount
    FROM (
        SELECT
            TRIM(payment_id) AS payment_id,
            TRIM(order_id)   AS order_id,
            CAST(NULLIF(TRIM(amount), '') AS DECIMAL(18,2)) AS payment_amount,
            ROW_NUMBER() OVER (PARTITION BY TRIM(payment_id) ORDER BY TRIM(order_id)) AS rn
        FROM retail_dw.ods_payments
    ) d
    WHERE rn = 1
      AND payment_id IS NOT NULL AND order_id IS NOT NULL
      AND payment_amount > 0                        -- R3
) pay
JOIN (
    SELECT order_id, customer_id, store_id, order_date
    FROM (
        SELECT TRIM(order_id) AS order_id, TRIM(customer_id) AS customer_id,
               TRIM(store_id) AS store_id,
               TO_DATE(NULLIF(TRIM(order_date), '')) AS order_date,
               ROW_NUMBER() OVER (PARTITION BY TRIM(order_id) ORDER BY TRIM(order_date)) AS rn2
        FROM retail_dw.ods_orders
    ) x WHERE rn2 = 1
      AND ('${hivevar:biz_date}' = 'ALL' OR DATE_FORMAT(order_date, 'yyyy-MM-dd') = '${hivevar:biz_date}')
) o ON pay.order_id = o.order_id;

-- ----------------------------------------------------------------------------
-- 四、退款事实表（R5 日期代理：经订单明细关联订单取下单日期）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dwd_fact_return PARTITION (dt)
SELECT
    ret.return_id,
    ret.order_item_id,
    oi.order_id,
    oi.product_id,
    o.store_id,
    ret.refund_amount,
    o.order_date AS return_date,
    DATE_FORMAT(o.order_date, 'yyyy-MM-dd') AS dt
FROM (
    SELECT return_id, order_item_id, refund_amount
    FROM (
        SELECT
            TRIM(return_id)     AS return_id,
            TRIM(order_item_id) AS order_item_id,
            CAST(NULLIF(TRIM(refund), '') AS DECIMAL(18,2)) AS refund_amount,
            ROW_NUMBER() OVER (PARTITION BY TRIM(return_id) ORDER BY TRIM(order_item_id)) AS rn
        FROM retail_dw.ods_returns
    ) d
    WHERE rn = 1
      AND return_id IS NOT NULL AND order_item_id IS NOT NULL
      AND refund_amount > 0                         -- R3
) ret
JOIN (
    SELECT DISTINCT TRIM(order_item_id) AS order_item_id, TRIM(order_id) AS order_id,
           TRIM(product_id) AS product_id
    FROM retail_dw.ods_order_items
    WHERE NULLIF(TRIM(order_item_id), '') IS NOT NULL
) oi ON ret.order_item_id = oi.order_item_id
JOIN (
    SELECT order_id, store_id, order_date
    FROM (
        SELECT TRIM(order_id) AS order_id, TRIM(store_id) AS store_id,
               TO_DATE(NULLIF(TRIM(order_date), '')) AS order_date,
               ROW_NUMBER() OVER (PARTITION BY TRIM(order_id) ORDER BY TRIM(order_date)) AS rn3
        FROM retail_dw.ods_orders
    ) x WHERE rn3 = 1
      AND ('${hivevar:biz_date}' = 'ALL' OR DATE_FORMAT(order_date, 'yyyy-MM-dd') = '${hivevar:biz_date}')
) o ON oi.order_id = o.order_id;

-- ----------------------------------------------------------------------------
-- 五、日期维度（按订单日期范围一次性生成，全量覆盖，可重复执行）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dwd_dim_date
SELECT
    DATE_FORMAT(d.calendar_date, 'yyyy-MM-dd') AS date_key,
    d.calendar_date,
    YEAR(d.calendar_date)              AS year_num,
    QUARTER(d.calendar_date)           AS quarter_num,
    MONTH(d.calendar_date)             AS month_num,
    WEEKOFYEAR(d.calendar_date)        AS week_of_year,
    CAST(DATE_FORMAT(d.calendar_date, 'u') AS INT) AS day_of_week,  -- u: 1=周一 ... 7=周日
    CASE WHEN DATE_FORMAT(d.calendar_date, 'u') IN ('6', '7') THEN 1 ELSE 0 END AS is_weekend
FROM (
    SELECT DATE_ADD(bd.min_dt, pe.pos) AS calendar_date
    FROM (SELECT MIN(TO_DATE(order_date)) AS min_dt,
                 MAX(TO_DATE(order_date)) AS max_dt
          FROM retail_dw.ods_orders
          WHERE NULLIF(TRIM(order_date), '') IS NOT NULL) bd
    LATERAL VIEW POSEXPLODE(
        SPLIT(SPACE(CAST(DATEDIFF(bd.max_dt, bd.min_dt) AS INT)), ' ')
    ) pe AS pos, val
) d;
