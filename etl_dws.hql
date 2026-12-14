-- =============================================================================
-- DWS 汇总层加工（纯 Hive SQL）
-- 数据源：DWD 三张事实表 + SCD 维度表；有效订单统一口径 is_cancelled = 0
-- 执行： hive --hivevar biz_date=2026-12-14 -f sql/03_dws/etl_dws.hql
--       全量重跑传 --hivevar biz_date=ALL
-- =============================================================================

SET hive.exec.dynamic.partition=true;
SET hive.exec.dynamic.partition.mode=nonstrict;
SET hive.auto.convert.join=true;

-- ----------------------------------------------------------------------------
-- 1. 门店日销售汇总
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dws_store_sales_daily PARTITION (dt)
SELECT
    s.store_id,
    st.city,
    s.valid_order_cnt,
    s.customer_cnt,
    s.sales_qty,
    s.gmv_amount,
    s.net_gmv_amount,
    COALESCE(pay.payment_amount, 0)                       AS payment_amount,
    COALESCE(ref.refund_amount, 0)                        AS refund_amount,
    CASE WHEN s.net_gmv_amount > 0
         THEN COALESCE(ref.refund_amount, 0) / s.net_gmv_amount
         ELSE 0 END                                      AS refund_rate,
    CASE WHEN s.valid_order_cnt > 0
         THEN s.net_gmv_amount / s.valid_order_cnt
         ELSE 0 END                                      AS avg_order_value,
    s.dt
FROM (
    SELECT
        dt, store_id,
        COUNT(DISTINCT order_id)                          AS valid_order_cnt,
        COUNT(DISTINCT customer_id)                       AS customer_cnt,
        SUM(qty)                                          AS sales_qty,
        SUM(gross_amount)                                 AS gmv_amount,
        SUM(net_amount)                                   AS net_gmv_amount
    FROM retail_dw.dwd_fact_order_item
    WHERE is_cancelled = 0
      AND ('${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}')
    GROUP BY dt, store_id
) s
LEFT JOIN (
    SELECT store_id, city FROM retail_dw.dwd_dim_store
) st ON s.store_id = st.store_id
LEFT JOIN (
    SELECT dt, store_id, SUM(payment_amount) AS payment_amount
    FROM retail_dw.dwd_fact_payment
    WHERE '${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}'
    GROUP BY dt, store_id
) pay ON s.dt = pay.dt AND s.store_id = pay.store_id
LEFT JOIN (
    SELECT dt, store_id, SUM(refund_amount) AS refund_amount
    FROM retail_dw.dwd_fact_order_item
    WHERE is_returned = 1
      AND ('${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}')
    GROUP BY dt, store_id
) ref ON s.dt = ref.dt AND s.store_id = ref.store_id;

-- ----------------------------------------------------------------------------
-- 2. 商品日销售汇总（仅统计有效订单内的销售）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dws_product_sales_daily PARTITION (dt)
SELECT
    f.product_id,
    MAX(f.category_id)                                   AS category_id,
    MAX(f.supplier_id)                                   AS supplier_id,
    COUNT(DISTINCT f.order_id)                           AS order_cnt,
    SUM(f.qty)                                           AS sales_qty,
    SUM(f.gross_amount)                                  AS gmv_amount,
    SUM(f.net_amount)                                    AS net_gmv_amount,
    COALESCE(r.refund_amount, 0)                         AS refund_amount,
    f.dt
FROM retail_dw.dwd_fact_order_item f
LEFT JOIN (
    SELECT dt, product_id, SUM(refund_amount) AS refund_amount
    FROM retail_dw.dwd_fact_order_item
    WHERE is_returned = 1
      AND ('${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}')
    GROUP BY dt, product_id
) r ON f.dt = r.dt AND f.product_id = r.product_id
WHERE f.is_cancelled = 0
  AND ('${hivevar:biz_date}' = 'ALL' OR f.dt = '${hivevar:biz_date}')
GROUP BY f.dt, f.product_id, r.refund_amount;

-- ----------------------------------------------------------------------------
-- 3. 客户消费日汇总（城市取拉链当前版本）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dws_customer_consume_daily PARTITION (dt)
SELECT
    f.customer_id,
    c.city                                               AS city,
    COUNT(DISTINCT f.order_id)                           AS order_cnt,
    SUM(f.qty)                                           AS sales_qty,
    SUM(f.gross_amount)                                  AS gmv_amount,
    SUM(f.net_amount)                                    AS net_gmv_amount,
    COALESCE(pay.payment_amount, 0)                      AS payment_amount,
    COALESCE(ref.refund_amount, 0)                       AS refund_amount,
    f.dt
FROM (
    SELECT dt, customer_id, order_id, qty, gross_amount, net_amount
    FROM retail_dw.dwd_fact_order_item
    WHERE is_cancelled = 0
      AND ('${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}')
) f
LEFT JOIN (
    SELECT customer_id, city
    FROM retail_dw.dwd_dim_customer
    WHERE current_flag = 1
) c ON f.customer_id = c.customer_id
LEFT JOIN (
    SELECT dt, customer_id, SUM(payment_amount) AS payment_amount
    FROM retail_dw.dwd_fact_payment
    WHERE '${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}'
    GROUP BY dt, customer_id
) pay ON f.dt = pay.dt AND f.customer_id = pay.customer_id
LEFT JOIN (
    SELECT dt, customer_id, SUM(refund_amount) AS refund_amount
    FROM retail_dw.dwd_fact_order_item
    WHERE is_returned = 1
      AND ('${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}')
    GROUP BY dt, customer_id
) ref ON f.dt = ref.dt AND f.customer_id = ref.customer_id
GROUP BY f.dt, f.customer_id, c.city, pay.payment_amount, ref.refund_amount;

-- ----------------------------------------------------------------------------
-- 4. 退款日汇总（门店 x 商品粒度，数据源为退款事实表）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.dws_refund_daily PARTITION (dt)
SELECT
    r.store_id,
    r.product_id,
    p.category_id,
    COUNT(DISTINCT r.return_id)                          AS refund_cnt,
    COUNT(DISTINCT r.order_item_id)                      AS refund_item_cnt,
    SUM(r.refund_amount)                                 AS refund_amount,
    r.dt
FROM (
    SELECT dt, return_id, order_item_id, product_id, store_id, refund_amount
    FROM retail_dw.dwd_fact_return
    WHERE '${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}'
) r
LEFT JOIN (
    SELECT product_id, MAX(category_id) AS category_id
    FROM retail_dw.dwd_dim_product WHERE current_flag = 1
    GROUP BY product_id
) p ON r.product_id = p.product_id
GROUP BY r.dt, r.store_id, r.product_id, p.category_id;
