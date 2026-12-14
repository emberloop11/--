-- =============================================================================
-- 数仓优化脚本（纯 Hive SQL / Hive 参数，不含 Spark）
-- 分类：分区裁剪、小文件合并、表属性调整、数据倾斜治理
-- =============================================================================

-- ----------------------------------------------------------------------------
-- OPT1 分区裁剪：所有查询必须带 dt 过滤，避免全表扫描
-- ----------------------------------------------------------------------------
-- 反例（禁止）：无分区条件扫描事实全表
-- SELECT * FROM retail_dw.dwd_fact_order_item WHERE store_id = 'S001';
-- 正例：分区过滤 + 维度广播
SET hive.auto.convert.join=true;
SET mapjoin.smalltable.filesize=67108864;   -- 64MB 以下小表自动 MapJoin

SELECT f.dt, s.city, SUM(f.net_amount) AS net_gmv
FROM retail_dw.dwd_fact_order_item f
JOIN retail_dw.dwd_dim_store s ON f.store_id = s.store_id
WHERE f.dt BETWEEN '2026-12-08' AND '2026-12-14'   -- 强制分区裁剪
GROUP BY f.dt, s.city;

-- ----------------------------------------------------------------------------
-- OPT2 小文件合并
-- ----------------------------------------------------------------------------
-- 2.1 写入侧合并：任务级参数（建议加到 DWD/DWS/ADS ETL 脚本头部）
SET hive.merge.mapfiles=true;
SET hive.merge.mapredfiles=true;
SET hive.merge.size.per.task=268435456;        -- 合并后目标文件 256MB
SET hive.merge.smallfiles.avgsize=16777216;    -- 平均文件小于 16MB 触发合并

-- 2.2 ORC 表存量小文件治理：CONCATENATE 按分区合并（在线执行，无需重写 SQL）
ALTER TABLE retail_dw.dwd_fact_order_item
PARTITION (dt='2026-12-14') CONCATENATE;
ALTER TABLE retail_dw.dws_store_sales_daily
PARTITION (dt='2026-12-14') CONCATENATE;

-- 2.3 通用重写式合并（非 ORC 或需要重算时使用，保证幂等）
INSERT OVERWRITE TABLE retail_dw.dws_product_sales_daily PARTITION (dt)
SELECT product_id, category_id, supplier_id, order_cnt, sales_qty,
       gmv_amount, net_gmv_amount, refund_amount, dt
FROM retail_dw.dws_product_sales_daily
WHERE dt = '2026-12-14';

-- ----------------------------------------------------------------------------
-- OPT3 表属性调整
-- ----------------------------------------------------------------------------
-- 3.1 统一 ORC + Snappy 与统计信息自动收集（提升 CBO 估算与执行计划质量）
ALTER TABLE retail_dw.dwd_fact_order_item
SET TBLPROPERTIES (
    'orc.compress'='SNAPPY',
    'orc.create.index'='true',
    'orc.bloom.filter.columns'='store_id,product_id,customer_id',
    'parquet.compression'='SNAPPY'
);

-- 3.2 手动收集统计信息（CBO 依赖，大表按分区收集）
ANALYZE TABLE retail_dw.dwd_fact_order_item
PARTITION (dt='2026-12-14') COMPUTE STATISTICS;
ANALYZE TABLE retail_dw.dwd_fact_order_item
PARTITION (dt='2026-12-14') COMPUTE STATISTICS FOR COLUMNS;

-- 3.3 并发与并行度调节（按集群资源在会话级设置）
SET hive.exec.parallel=true;
SET hive.exec.parallel.thread.number=8;
SET hive.vectorized.execution.enabled=true;          -- ORC 向量化执行
SET hive.vectorized.execution.reduce.enabled=true;
SET mapreduce.input.fileinputformat.split.maxsize=268435456;

-- ----------------------------------------------------------------------------
-- OPT4 数据倾斜治理
-- ----------------------------------------------------------------------------
-- 4.1 GROUP BY 倾斜：开启负载均衡，自动两阶段聚合
SET hive.groupby.skewindata=true;
SET hive.map.aggr=true;

-- 4.2 JOIN 倾斜写法 A：小表 MapJoin（维度表场景）
SELECT /*+ MAPJOIN(s) */
       f.dt, s.city, SUM(f.net_amount)
FROM retail_dw.dwd_fact_order_item f
JOIN retail_dw.dwd_dim_store s ON f.store_id = s.store_id
WHERE f.dt = '2026-12-14'
GROUP BY f.dt, s.city;

-- 4.3 JOIN 倾斜写法 B：热点 Key 加盐打散（少数门店/商品占绝大部分流量时）
--     给倾斜 key 加随机前缀，扩容到 10 个 reducer 处理后再聚合
SELECT
    CONCAT(sk.store_id, '') AS store_id,
    SUM(sk.net_amount)      AS net_gmv
FROM (
    SELECT
        CASE
            WHEN f.store_id IN ('S001', 'S002')              -- 已知热点 key
            THEN CONCAT(f.store_id, '_', CAST(CAST(RAND() * 10 AS INT) AS STRING))
            ELSE f.store_id
        END AS store_id,
        f.net_amount
    FROM retail_dw.dwd_fact_order_item f
    WHERE f.dt = '2026-12-14'
) sk
GROUP BY sk.store_id;

-- 4.4 建表期声明倾斜 Key（Hive 自动为倾斜 key 启用独立处理计划）
ALTER TABLE retail_dw.dwd_fact_order_item
SKEWED BY (store_id) ON ('S001', 'S002')
STORED AS DIRECTORIES;

-- 4.5 空值 Key 倾斜：JOIN 前把 NULL 赋随机值，避免 NULL 全落一个 reducer
SELECT f.*, c.city
FROM retail_dw.dwd_fact_order_item f
LEFT JOIN retail_dw.dwd_dim_customer c
  ON COALESCE(f.customer_id, CONCAT('NULL_', CAST(CAST(RAND() * 100 AS INT) AS STRING))) = c.customer_id
WHERE f.dt = '2026-12-14';
