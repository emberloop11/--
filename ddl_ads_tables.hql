-- =============================================================================
-- ADS 应用报表层建表：4 张报表宽表，dt 分区、ORC + Snappy
-- 执行： hive -f sql/04_ads/ddl_ads_tables.hql
-- =============================================================================

-- 1. 全局经营 KPI 日报（含环比） --------------------------------------------
CREATE TABLE IF NOT EXISTS retail_dw.ads_kpi_overview_daily (
    gmv_amount              DECIMAL(20,2) COMMENT '折前 GMV',
    net_gmv_amount          DECIMAL(20,2) COMMENT '折后净 GMV',
    valid_order_cnt         BIGINT COMMENT '有效订单数',
    customer_cnt            BIGINT COMMENT '下单客户数',
    sales_qty               BIGINT COMMENT '销售件数',
    avg_order_value         DECIMAL(18,2) COMMENT '客单价',
    payment_amount          DECIMAL(20,2) COMMENT '回款金额',
    refund_amount           DECIMAL(20,2) COMMENT '退款金额',
    refund_rate             DECIMAL(10,4) COMMENT '退款率',
    prev_net_gmv_amount     DECIMAL(20,2) COMMENT '前一日净 GMV',
    wow_net_gmv_pct         DECIMAL(10,4) COMMENT '净 GMV 日环比'
)
PARTITIONED BY (dt STRING)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 2. 门店销售排行日报 -------------------------------------------------------
CREATE TABLE IF NOT EXISTS retail_dw.ads_store_sales_report (
    store_id                STRING COMMENT '门店编号',
    city                    STRING COMMENT '门店城市',
    valid_order_cnt         BIGINT COMMENT '有效订单数',
    net_gmv_amount          DECIMAL(20,2) COMMENT '净 GMV',
    avg_order_value         DECIMAL(18,2) COMMENT '客单价',
    refund_rate             DECIMAL(10,4) COMMENT '退款率',
    prev_net_gmv_amount     DECIMAL(20,2) COMMENT '前一日净 GMV',
    wow_net_gmv_pct         DECIMAL(10,4) COMMENT '净 GMV 日环比',
    sales_rank              INT COMMENT '门店净 GMV 排名（当日）'
)
PARTITIONED BY (dt STRING)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 3. 商品销售排行日报 -------------------------------------------------------
CREATE TABLE IF NOT EXISTS retail_dw.ads_product_sales_rank (
    product_id              STRING COMMENT '商品编号',
    category_id             STRING COMMENT '类目编号',
    category_name           STRING COMMENT '类目名称',
    sales_qty               BIGINT COMMENT '销量',
    net_gmv_amount          DECIMAL(20,2) COMMENT '净 GMV',
    refund_amount           DECIMAL(20,2) COMMENT '退款金额',
    qty_rank                INT COMMENT '销量排名',
    gmv_rank                INT COMMENT '净 GMV 排名'
)
PARTITIONED BY (dt STRING)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 4. 客户价值分层报表（累计口径 + 当日快照） --------------------------------
CREATE TABLE IF NOT EXISTS retail_dw.ads_customer_value_report (
    customer_id             STRING COMMENT '客户编号',
    city                    STRING COMMENT '客户城市',
    cum_order_cnt           BIGINT COMMENT '累计有效订单数',
    cum_net_gmv_amount      DECIMAL(20,2) COMMENT '累计净 GMV',
    cum_refund_amount       DECIMAL(20,2) COMMENT '累计退款金额',
    value_tier              STRING COMMENT '价值分层 HIGH/MID/LOW',
    last_order_dt           STRING COMMENT '最近下单日期'
)
PARTITIONED BY (dt STRING COMMENT '报表生成日期（分区内为截至当日的累计口径）')
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');
