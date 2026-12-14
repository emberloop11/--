-- =============================================================================
-- DWD 明细层建表：3 张事务事实表 + 2 张 SCD2 拉链维 + 4 张 SCD1 全量维 + 日期维
-- 统一 ORC + Snappy；事实表按 dt(业务日期) 分区，维度表非分区
-- 执行： hive --hivevar biz_date=2026-12-14 -f sql/02_dwd/ddl_dwd_tables.hql
-- =============================================================================

-- ----------------------------------------------------------------------------
-- 一、SCD2 缓慢变化维度（拉链表，非分区，整表 INSERT OVERWRITE）
-- ----------------------------------------------------------------------------

-- 1. 客户拉链维：跟踪 city 变更
CREATE TABLE IF NOT EXISTS retail_dw.dwd_dim_customer (
    customer_id   STRING COMMENT '客户编号',
    city          STRING COMMENT '客户城市（拉链跟踪字段）',
    signup_date   DATE   COMMENT '注册日期',
    row_hash      STRING COMMENT '可变属性哈希，用于识别变更',
    start_date    DATE   COMMENT '版本生效日期',
    end_date      DATE   COMMENT '版本失效日期，9999-12-31 表示当前版本',
    current_flag  TINYINT COMMENT '1=当前版本 0=历史版本'
)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 2. 商品拉链维：跟踪 price 变更
CREATE TABLE IF NOT EXISTS retail_dw.dwd_dim_product (
    product_id    STRING COMMENT '商品编号',
    category_id   STRING COMMENT '类目编号',
    supplier_id   STRING COMMENT '供应商编号',
    price         DECIMAL(18,2) COMMENT '商品挂牌单价（拉链跟踪字段）',
    row_hash      STRING COMMENT '可变属性哈希',
    start_date    DATE   COMMENT '版本生效日期',
    end_date      DATE   COMMENT '版本失效日期',
    current_flag  TINYINT COMMENT '1=当前版本 0=历史版本'
)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- ----------------------------------------------------------------------------
-- 二、SCD1 全量覆盖维度（小表，每日全量重写）
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS retail_dw.dwd_dim_store (
    store_id  STRING COMMENT '门店编号',
    city      STRING COMMENT '门店城市'
)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

CREATE TABLE IF NOT EXISTS retail_dw.dwd_dim_category (
    category_id    STRING COMMENT '类目编号',
    category_name  STRING COMMENT '类目名称'
)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

CREATE TABLE IF NOT EXISTS retail_dw.dwd_dim_supplier (
    supplier_id  STRING COMMENT '供应商编号',
    country      STRING COMMENT '供应商国家'
)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

CREATE TABLE IF NOT EXISTS retail_dw.dwd_dim_promotion (
    promotion_id  STRING COMMENT '促销活动编号',
    discount_pct  DECIMAL(5,2) COMMENT '折扣百分比，如 24.00 表示减 24%'
)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 日期维度（一次性按订单日期范围生成，见 etl_dwd_facts.hql 末尾）
CREATE TABLE IF NOT EXISTS retail_dw.dwd_dim_date (
    date_key       STRING COMMENT 'yyyy-MM-dd',
    calendar_date  DATE   COMMENT '日历日期',
    year_num       INT    COMMENT '年',
    quarter_num    INT    COMMENT '季度 1-4',
    month_num      INT    COMMENT '月份 1-12',
    week_of_year   INT    COMMENT '年内周次',
    day_of_week    INT    COMMENT '星期几 1=周一 ... 7=周日',
    is_weekend     TINYINT COMMENT '是否周末 1/0'
)
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- ----------------------------------------------------------------------------
-- 三、事务事实表（dt 动态分区，ORC + Snappy）
-- ----------------------------------------------------------------------------

-- 3. 订单明细事实表（核心事实，一行 = 一条有效订单明细）
CREATE TABLE IF NOT EXISTS retail_dw.dwd_fact_order_item (
    order_item_id     STRING COMMENT '订单明细编号（事实主键）',
    order_id          STRING COMMENT '订单编号',
    customer_id       STRING COMMENT '客户编号',
    store_id          STRING COMMENT '门店编号',
    product_id        STRING COMMENT '商品编号',
    category_id       STRING COMMENT '类目编号（冗余自商品维）',
    supplier_id       STRING COMMENT '供应商编号（冗余自商品维）',
    promotion_id      STRING COMMENT '促销活动编号',
    qty               BIGINT COMMENT '购买数量',
    unit_price        DECIMAL(18,2) COMMENT '成交单价',
    gross_amount      DECIMAL(18,2) COMMENT '折前金额 qty*unit_price',
    discount_pct      DECIMAL(5,2) COMMENT '实际折扣百分比，无活动为 0',
    net_amount        DECIMAL(18,2) COMMENT '折后金额',
    is_cancelled      TINYINT COMMENT '物流是否取消 1/0',
    is_returned       TINYINT COMMENT '该明细是否发生退款 1/0',
    refund_amount     DECIMAL(18,2) COMMENT '该明细退款金额，无退款为 0',
    order_date        DATE COMMENT '下单日期'
)
COMMENT '订单明细事务事实表'
PARTITIONED BY (dt STRING COMMENT '业务日期 yyyy-MM-dd，取下单日期')
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 4. 支付事实表（支付表无日期，日期代理取订单下单日期）
CREATE TABLE IF NOT EXISTS retail_dw.dwd_fact_payment (
    payment_id      STRING COMMENT '支付流水编号（事实主键）',
    order_id        STRING COMMENT '订单编号',
    customer_id     STRING COMMENT '客户编号',
    store_id        STRING COMMENT '门店编号',
    payment_amount  DECIMAL(18,2) COMMENT '支付金额',
    pay_date        DATE COMMENT '支付日期（代理：订单下单日期）'
)
PARTITIONED BY (dt STRING COMMENT '业务日期，取订单下单日期')
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');

-- 5. 退款事实表（退款表无日期，日期代理取原订单下单日期）
CREATE TABLE IF NOT EXISTS retail_dw.dwd_fact_return (
    return_id       STRING COMMENT '退款编号（事实主键）',
    order_item_id   STRING COMMENT '订单明细编号',
    order_id        STRING COMMENT '订单编号',
    product_id      STRING COMMENT '商品编号',
    store_id        STRING COMMENT '门店编号',
    refund_amount   DECIMAL(18,2) COMMENT '退款金额',
    return_date     DATE COMMENT '退款日期（代理：原订单下单日期）'
)
PARTITIONED BY (dt STRING COMMENT '业务日期，取原订单下单日期')
STORED AS ORC
TBLPROPERTIES ('orc.compress'='SNAPPY');
