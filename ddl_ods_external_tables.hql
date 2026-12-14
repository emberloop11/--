-- =============================================================================
-- ODS 层：12 张外部表 DDL
-- 设计要点：
--   1. 全部外部表 + TEXTFILE + OpenCSVSerde，能正确处理双引号包裹、字段内逗号；
--   2. ODS 字段一律 STRING 原文落地，类型转换在 DWD 层完成，避免脏数据导致读表失败；
--   3. skip.header.line.count=1 跳过 CSV 表头；
--   4. LOCATION 与 shell 上传路径严格一致。
-- 执行： hive -f sql/01_ods/ddl_ods_external_tables.hql
-- =============================================================================

CREATE DATABASE IF NOT EXISTS retail_dw
COMMENT '零售交易离线数仓'
LOCATION '/data/retail_dw/db';

-- 通用 SerDe 属性（OpenCSVSerde）：
--   quoteChar  双引号包裹字符
--   escapeChar 反斜杠转义
-- 每张表单独声明，保证可独立执行。

-- 1. 客户主数据 -------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_customers (
    customer_id  STRING COMMENT '客户编号',
    city         STRING COMMENT '客户所在城市',
    signup_date  STRING COMMENT '注册日期 yyyy-MM-dd'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/customers'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 2. 门店主数据 -------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_stores (
    store_id  STRING COMMENT '门店编号',
    city      STRING COMMENT '门店城市'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/stores'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 3. 员工 -------------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_employees (
    employee_id  STRING COMMENT '员工编号',
    store_id     STRING COMMENT '所属门店编号',
    salary       STRING COMMENT '薪资'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/employees'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 4. 商品类目 ---------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_categories (
    category_id    STRING COMMENT '类目编号',
    category_name  STRING COMMENT '类目名称'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/categories'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 5. 供应商 -----------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_suppliers (
    supplier_id  STRING COMMENT '供应商编号',
    country      STRING COMMENT '供应商国家'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/suppliers'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 6. 商品 -------------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_products (
    product_id   STRING COMMENT '商品编号',
    category_id  STRING COMMENT '类目编号',
    supplier_id  STRING COMMENT '供应商编号',
    price        STRING COMMENT '挂牌单价'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/products'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 7. 促销活动 ---------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_promotions (
    promotion_id  STRING COMMENT '促销活动编号',
    discount      STRING COMMENT '折扣百分比，24 表示减 24%'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/promotions'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 8. 订单主表 ---------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_orders (
    order_id      STRING COMMENT '订单编号',
    customer_id   STRING COMMENT '客户编号',
    store_id      STRING COMMENT '门店编号',
    order_date    STRING COMMENT '下单日期 yyyy-MM-dd',
    promotion_id  STRING COMMENT '促销活动编号，可为空'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/orders'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 9. 订单明细 ---------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_order_items (
    order_item_id  STRING COMMENT '订单明细编号',
    order_id       STRING COMMENT '订单编号',
    product_id     STRING COMMENT '商品编号',
    qty            STRING COMMENT '购买数量',
    price          STRING COMMENT '成交单价'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/order_items'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 10. 支付流水 --------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_payments (
    payment_id  STRING COMMENT '支付流水编号',
    order_id    STRING COMMENT '订单编号',
    amount      STRING COMMENT '支付金额'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/payments'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 11. 物流运单 --------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_shipments (
    shipment_id  STRING COMMENT '运单编号',
    order_id     STRING COMMENT '订单编号',
    status       STRING COMMENT '物流状态'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/shipments'
TBLPROPERTIES ('skip.header.line.count'='1');

-- 12. 退款记录 --------------------------------------------------------------
CREATE EXTERNAL TABLE IF NOT EXISTS retail_dw.ods_returns (
    return_id      STRING COMMENT '退款编号',
    order_item_id  STRING COMMENT '订单明细编号',
    refund         STRING COMMENT '退款金额'
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar'=',', 'quoteChar'='"', 'escapeChar'='\\')
STORED AS TEXTFILE
LOCATION '/data/retail_dw/ods/returns'
TBLPROPERTIES ('skip.header.line.count'='1');

-- =============================================================================
-- 建表后自检：应返回 12 行
-- =============================================================================
-- SHOW TABLES IN retail_dw LIKE 'ods_*';
-- 各表行数抽查：
-- SELECT 'customers'  AS t, COUNT(*) FROM retail_dw.ods_customers
-- UNION ALL SELECT 'stores',      COUNT(*) FROM retail_dw.ods_stores
-- UNION ALL SELECT 'orders',      COUNT(*) FROM retail_dw.ods_orders
-- UNION ALL SELECT 'order_items', COUNT(*) FROM retail_dw.ods_order_items
-- UNION ALL SELECT 'payments',    COUNT(*) FROM retail_dw.ods_payments
-- UNION ALL SELECT 'returns',     COUNT(*) FROM retail_dw.ods_returns;
