-- =============================================================================
-- DWS 汇总层建表：4 张公共汇总宽表，全部 dt 分区、ORC + Snappy
-- 执行： hive -f sql/03_dws/ddl_dws_tables.hql
-- =============================================================================

-- 1. 门店日销售汇总 ---------------------------------------------------------
CREATE TABLE IF NOT EXISTS retail_dw.dws_store_sales_daily (
    store_id           STRING COMMENT '门店编号',
    city               STRING COMMENT '门店城市',
    valid_order_cnt    BIGINT COMMENT '有效订单数（取消订单不计入）',
    customer_cnt       BIGINT COMMENT '下单客户数（去重）',
    sales_qty          BIGINT COMMENT '销售件数',
    gmv_amount         DECIMAL(20,2) COMMENT '折前 GMV',
    net_gmv_amount     DECIMAL(20,2) COMMENT '折后净 GMV',
    payment_amount     DECIMAL(20,2) COMMENT '回款金额',
    refund_amount      DECIMAL(20,2) COMMENT '退款金额',
    refund_rate        DECIMAL(10,4) COMMENT '退款率=退款/净GMV',
    avg_order_value    DECIMAL(18,2) COMMENT '客单价=净GMV/有效订单数'
)
COMMENT '门店日销售汇总宽表'
PARTITIONED BY (dt STRING)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 2. 商品日销售汇总 ---------------------------------------------------------
CREATE TABLE IF NOT EXISTS retail_dw.dws_product_sales_daily (
    product_id         STRING COMMENT '商品编号',
    category_id        STRING COMMENT '类目编号',
    supplier_id        STRING COMMENT '供应商编号',
    order_cnt          BIGINT COMMENT '涉及订单数（去重）',
    sales_qty          BIGINT COMMENT '销量（件数）',
    gmv_amount         DECIMAL(20,2) COMMENT '折前 GMV',
    net_gmv_amount     DECIMAL(20,2) COMMENT '折后净 GMV',
    refund_amount      DECIMAL(20,2) COMMENT '退款金额'
)
COMMENT '商品日销售汇总宽表'
PARTITIONED BY (dt STRING)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 3. 客户消费日汇总（每日快照，支撑客户价值分层） ---------------------------
CREATE TABLE IF NOT EXISTS retail_dw.dws_customer_consume_daily (
    customer_id        STRING COMMENT '客户编号',
    city               STRING COMMENT '客户城市（取拉链当前版本）',
    order_cnt          BIGINT COMMENT '当日有效订单数',
    sales_qty          BIGINT COMMENT '当日购买件数',
    gmv_amount         DECIMAL(20,2) COMMENT '当日折前 GMV',
    net_gmv_amount     DECIMAL(20,2) COMMENT '当日折后净 GMV',
    payment_amount     DECIMAL(20,2) COMMENT '当日回款金额',
    refund_amount      DECIMAL(20,2) COMMENT '当日退款金额'
)
COMMENT '客户消费日汇总宽表'
PARTITIONED BY (dt STRING)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 4. 退款日汇总（门店 x 商品粒度） ------------------------------------------
CREATE TABLE IF NOT EXISTS retail_dw.dws_refund_daily (
    store_id           STRING COMMENT '门店编号',
    product_id         STRING COMMENT '商品编号',
    category_id        STRING COMMENT '类目编号',
    refund_cnt         BIGINT COMMENT '退款笔数',
    refund_item_cnt    BIGINT COMMENT '退款明细件数（去重订单明细）',
    refund_amount      DECIMAL(20,2) COMMENT '退款金额'
)
COMMENT '退款日汇总宽表'
PARTITIONED BY (dt STRING)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');
