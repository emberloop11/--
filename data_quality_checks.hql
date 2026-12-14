-- =============================================================================
-- 数据质量校验脚本（纯 Hive SQL，只读不写）
-- 约定：每条校验的【预期结果为 0 行或 cnt=0】；返回异常行即触发人工排查
-- 执行： hive --hivevar biz_date=2026-12-14 -f sql/05_dq/data_quality_checks.hql
-- =============================================================================

-- ----------------------------------------------------------------------------
-- DQ1 主键重复校验
-- ----------------------------------------------------------------------------
-- 1.1 ODS 原始表主键重复（上游抽取质量）
SELECT 'ods_orders'        AS tbl, order_id      AS pk, COUNT(*) AS dup_cnt
FROM retail_dw.ods_orders GROUP BY order_id      HAVING COUNT(*) > 1
UNION ALL
SELECT 'ods_order_items', order_item_id, COUNT(*)
FROM retail_dw.ods_order_items GROUP BY order_item_id HAVING COUNT(*) > 1
UNION ALL
SELECT 'ods_payments', payment_id, COUNT(*)
FROM retail_dw.ods_payments GROUP BY payment_id HAVING COUNT(*) > 1
UNION ALL
SELECT 'ods_returns', return_id, COUNT(*)
FROM retail_dw.ods_returns GROUP BY return_id HAVING COUNT(*) > 1;

-- 1.2 DWD 事实表分区内主键重复（清洗逻辑必须保证为 0）
SELECT 'dwd_fact_order_item' AS tbl, order_item_id AS pk, COUNT(*) AS dup_cnt
FROM retail_dw.dwd_fact_order_item
WHERE dt = '${hivevar:biz_date}'
GROUP BY order_item_id HAVING COUNT(*) > 1
UNION ALL
SELECT 'dwd_fact_payment', payment_id, COUNT(*)
FROM retail_dw.dwd_fact_payment
WHERE dt = '${hivevar:biz_date}'
GROUP BY payment_id HAVING COUNT(*) > 1
UNION ALL
SELECT 'dwd_fact_return', return_id, COUNT(*)
FROM retail_dw.dwd_fact_return
WHERE dt = '${hivevar:biz_date}'
GROUP BY return_id HAVING COUNT(*) > 1;

-- 1.3 SCD2 拉链当前版本唯一性（每个主键 current_flag=1 仅一行）
SELECT 'dwd_dim_customer' AS tbl, customer_id AS pk, COUNT(*) AS cur_cnt
FROM retail_dw.dwd_dim_customer WHERE current_flag = 1
GROUP BY customer_id HAVING COUNT(*) > 1
UNION ALL
SELECT 'dwd_dim_product', product_id, COUNT(*)
FROM retail_dw.dwd_dim_product WHERE current_flag = 1
GROUP BY product_id HAVING COUNT(*) > 1;

-- ----------------------------------------------------------------------------
-- DQ2 金额合法性校验
-- ----------------------------------------------------------------------------
-- 2.1 事实表出现 NULL/负数金额或非正数量（预期 0 行）
SELECT 'order_item_illegal_amount' AS chk, order_item_id AS biz_key,
       CAST(qty AS STRING) AS v1, CAST(unit_price AS STRING) AS v2
FROM retail_dw.dwd_fact_order_item
WHERE dt = '${hivevar:biz_date}'
  AND (qty IS NULL OR qty <= 0 OR unit_price IS NULL OR unit_price <= 0
       OR gross_amount IS NULL OR gross_amount <= 0
       OR net_amount IS NULL OR net_amount <= 0)
UNION ALL
SELECT 'payment_illegal_amount', payment_id, CAST(payment_amount AS STRING), NULL
FROM retail_dw.dwd_fact_payment
WHERE dt = '${hivevar:biz_date}' AND (payment_amount IS NULL OR payment_amount <= 0)
UNION ALL
SELECT 'return_illegal_amount', return_id, CAST(refund_amount AS STRING), NULL
FROM retail_dw.dwd_fact_return
WHERE dt = '${hivevar:biz_date}' AND (refund_amount IS NULL OR refund_amount <= 0);

-- 2.2 折后金额不得大于折前金额；退款不得超过明细折后金额（预期 0 行）
SELECT order_item_id, gross_amount, net_amount, refund_amount
FROM retail_dw.dwd_fact_order_item
WHERE dt = '${hivevar:biz_date}'
  AND (net_amount > gross_amount OR refund_amount > net_amount);

-- 2.3 订单级回款与折后 GMV 偏离度（>50% 列为疑似漏单/重复支付，预期 0 行）
SELECT o.order_id, o.net_gmv, COALESCE(p.paid, 0) AS paid
FROM (
    SELECT order_id, SUM(net_amount) AS net_gmv
    FROM retail_dw.dwd_fact_order_item
    WHERE dt = '${hivevar:biz_date}' AND is_cancelled = 0
    GROUP BY order_id
) o
LEFT JOIN (
    SELECT order_id, SUM(payment_amount) AS paid
    FROM retail_dw.dwd_fact_payment WHERE dt = '${hivevar:biz_date}'
    GROUP BY order_id
) p ON o.order_id = p.order_id
WHERE p.order_id IS NULL
   OR ABS(o.net_gmv - COALESCE(p.paid, 0)) / o.net_gmv > 0.5;

-- ----------------------------------------------------------------------------
-- DQ3 指标环比波动校验（门店净 GMV 日环比绝对值 > 30% 预警，预期仅大促等少数行）
-- 阈值 0.30 与业务确认后可调整
-- ----------------------------------------------------------------------------
SELECT dt, store_id, net_gmv_amount, prev_net_gmv_amount, wow_net_gmv_pct
FROM retail_dw.ads_store_sales_report
WHERE dt = '${hivevar:biz_date}'
  AND prev_net_gmv_amount IS NOT NULL
  AND ABS(wow_net_gmv_pct) > 0.30
ORDER BY ABS(wow_net_gmv_pct) DESC;

-- ----------------------------------------------------------------------------
-- DQ4 分层数据量一致性（ODS -> DWD 漏斗，DWD 行数 <= ODS 且不为 0）
-- ----------------------------------------------------------------------------
SELECT
    (SELECT COUNT(*) FROM retail_dw.ods_order_items)                         AS ods_items,
    (SELECT COUNT(*) FROM retail_dw.dwd_fact_order_item)                     AS dwd_items,
    (SELECT COUNT(DISTINCT order_id) FROM retail_dw.dwd_fact_order_item
       WHERE is_cancelled = 0)                                               AS dwd_valid_orders,
    (SELECT COUNT(*) FROM retail_dw.dwd_fact_payment)                        AS dwd_payments,
    (SELECT COUNT(*) FROM retail_dw.dwd_fact_return)                         AS dwd_returns;
