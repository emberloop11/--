-- =============================================================================
-- ADS 报表指标加工（纯 Hive SQL）
-- 环比口径：LAG 取上一自然日分区；客户分层按累计净 GMV 阈值打标
-- 执行： hive --hivevar biz_date=2026-12-14 -f sql/04_ads/etl_ads.hql
-- =============================================================================

SET hive.exec.dynamic.partition=true;
SET hive.exec.dynamic.partition.mode=nonstrict;

-- ----------------------------------------------------------------------------
-- 1. 全局经营 KPI 日报（基于门店日汇总上卷，环比用窗口函数）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.ads_kpi_overview_daily PARTITION (dt)
SELECT
    k.gmv_amount,
    k.net_gmv_amount,
    k.valid_order_cnt,
    k.customer_cnt,
    k.sales_qty,
    CASE WHEN k.valid_order_cnt > 0 THEN k.net_gmv_amount / k.valid_order_cnt ELSE 0 END AS avg_order_value,
    k.payment_amount,
    k.refund_amount,
    CASE WHEN k.net_gmv_amount > 0 THEN k.refund_amount / k.net_gmv_amount ELSE 0 END AS refund_rate,
    k.prev_net_gmv_amount,
    CASE WHEN k.prev_net_gmv_amount > 0
         THEN (k.net_gmv_amount - k.prev_net_gmv_amount) / k.prev_net_gmv_amount
         ELSE NULL END AS wow_net_gmv_pct,
    k.dt
FROM (
    SELECT
        dt,
        SUM(gmv_amount)       AS gmv_amount,
        SUM(net_gmv_amount)   AS net_gmv_amount,
        SUM(valid_order_cnt)  AS valid_order_cnt,
        SUM(customer_cnt)     AS customer_cnt,
        SUM(sales_qty)        AS sales_qty,
        SUM(payment_amount)   AS payment_amount,
        SUM(refund_amount)    AS refund_amount,
        LAG(SUM(net_gmv_amount), 1) OVER (ORDER BY dt) AS prev_net_gmv_amount
    FROM retail_dw.dws_store_sales_daily
    GROUP BY dt
) k
WHERE '${hivevar:biz_date}' = 'ALL' OR k.dt = '${hivevar:biz_date}';

-- ----------------------------------------------------------------------------
-- 2. 门店销售排行日报（门店级环比 + 当日排名）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.ads_store_sales_report PARTITION (dt)
SELECT
    store_id, city, valid_order_cnt, net_gmv_amount, avg_order_value, refund_rate,
    prev_net_gmv_amount, wow_net_gmv_pct, sales_rank, dt
FROM (
    SELECT
        d.store_id,
        MAX(d.city)               AS city,
        SUM(d.valid_order_cnt)    AS valid_order_cnt,
        SUM(d.net_gmv_amount)     AS net_gmv_amount,
        CASE WHEN SUM(d.valid_order_cnt) > 0 THEN SUM(d.net_gmv_amount) / SUM(d.valid_order_cnt) ELSE 0 END AS avg_order_value,
        CASE WHEN SUM(d.net_gmv_amount) > 0 THEN SUM(d.refund_amount) / SUM(d.net_gmv_amount) ELSE 0 END AS refund_rate,
        LAG(SUM(d.net_gmv_amount), 1) OVER (PARTITION BY d.store_id ORDER BY d.dt) AS prev_net_gmv_amount,
        CASE WHEN LAG(SUM(d.net_gmv_amount), 1) OVER (PARTITION BY d.store_id ORDER BY d.dt) > 0
             THEN (SUM(d.net_gmv_amount)
                   - LAG(SUM(d.net_gmv_amount), 1) OVER (PARTITION BY d.store_id ORDER BY d.dt))
                  / LAG(SUM(d.net_gmv_amount), 1) OVER (PARTITION BY d.store_id ORDER BY d.dt)
             ELSE NULL END        AS wow_net_gmv_pct,
        ROW_NUMBER() OVER (PARTITION BY d.dt ORDER BY SUM(d.net_gmv_amount) DESC) AS sales_rank,
        d.dt
    FROM retail_dw.dws_store_sales_daily d
    GROUP BY d.dt, d.store_id
) r
WHERE '${hivevar:biz_date}' = 'ALL' OR r.dt = '${hivevar:biz_date}';

-- ----------------------------------------------------------------------------
-- 3. 商品销售排行日报（销量/GMV 双榜，关联类目名称）
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.ads_product_sales_rank PARTITION (dt)
SELECT
    p.product_id,
    p.category_id,
    c.category_name,
    p.sales_qty,
    p.net_gmv_amount,
    p.refund_amount,
    ROW_NUMBER() OVER (PARTITION BY p.dt ORDER BY p.sales_qty DESC)     AS qty_rank,
    ROW_NUMBER() OVER (PARTITION BY p.dt ORDER BY p.net_gmv_amount DESC) AS gmv_rank,
    p.dt
FROM (
    SELECT
        dt, product_id, MAX(category_id) AS category_id,
        SUM(sales_qty) AS sales_qty,
        SUM(net_gmv_amount) AS net_gmv_amount,
        SUM(refund_amount) AS refund_amount
    FROM retail_dw.dws_product_sales_daily
    WHERE '${hivevar:biz_date}' = 'ALL' OR dt = '${hivevar:biz_date}'
    GROUP BY dt, product_id
) p
LEFT JOIN retail_dw.dwd_dim_category c ON p.category_id = c.category_id;

-- ----------------------------------------------------------------------------
-- 4. 客户价值分层（截至 biz_date 的累计口径，阈值可按业务调整）
--    HIGH: 累计净 GMV >= 10000；MID: >= 2000；其余 LOW
-- ----------------------------------------------------------------------------
INSERT OVERWRITE TABLE retail_dw.ads_customer_value_report PARTITION (dt)
SELECT
    cu.customer_id,
    cu.city,
    cu.cum_order_cnt,
    cu.cum_net_gmv_amount,
    cu.cum_refund_amount,
    CASE
        WHEN cu.cum_net_gmv_amount >= 10000 THEN 'HIGH'
        WHEN cu.cum_net_gmv_amount >= 2000  THEN 'MID'
        ELSE 'LOW'
    END AS value_tier,
    cu.last_order_dt,
    '${hivevar:biz_date}' AS dt
FROM (
    SELECT
        f.customer_id,
        MAX(c.city)                                          AS city,
        SUM(f.order_cnt)                                     AS cum_order_cnt,
        SUM(f.net_gmv_amount)                                AS cum_net_gmv_amount,
        SUM(f.refund_amount)                                 AS cum_refund_amount,
        MAX(f.dt)                                            AS last_order_dt
    FROM retail_dw.dws_customer_consume_daily f
    LEFT JOIN (
        SELECT customer_id, city FROM retail_dw.dwd_dim_customer WHERE current_flag = 1
    ) c ON f.customer_id = c.customer_id
    WHERE '${hivevar:biz_date}' = 'ALL' OR f.dt <= '${hivevar:biz_date}'
    GROUP BY f.customer_id
) cu;
