# 离线零售交易数仓项目（Hive SQL + HDFS，维度建模 ODS/DWD/DWS/ADS）

基于 Kaggle 公开数据集 **Retail Data Warehouse – 12 Table 1M+ Rows Dataset** 的完整可复现离线数仓工程。
数据由使用者自行下载，工程内不含任何伪造数据；全部主体加工逻辑为标准 Hive SQL，shell 仅用于本地文件上传 HDFS。

- 数据集：https://www.kaggle.com/datasets/datarspectrum/retail-data-warehouse-12-table-1m-rows-dataset
- 下载：`kaggle datasets download -d datarspectrum/retail-data-warehouse-12-table-1m-rows-dataset --unzip`

## 目录结构

```
retail_dw_hive/
├── README.md                         # 总入口（本文件）
├── docs/
│   ├── 01_项目前置说明.md             # 数据源/字段/指标口径/分层架构/SCD2/规范
│   ├── 02_数据准备指引.md             # 预处理、HDFS 上传、ODS 路径映射
│   ├── 03_ODS层.md                   # 外部表与分区加载
│   ├── 04_DWD明细层.md               # 清洗规则、SCD2、增量加载
│   ├── 05_DWS汇总层.md               # 4 张汇总宽表
│   ├── 06_ADS应用层.md               # 4 张报表与环比/分层
│   ├── 07_配套脚本与运行顺序.md       # DQ/优化/依赖顺序/调度
│   └── 08_结果验证.md                # 校验 SQL 与预期指标范围
├── shell/
│   ├── preprocess_csv.py             # 本地 CSV 文件级清洗（仅标准库）
│   ├── 00_upload_to_hdfs.sh          # HDFS 上传（Linux/网关机）
│   ├── 00_upload_to_hdfs.ps1         # HDFS 上传（Windows PowerShell 等价版）
│   └── run_pipeline.sh               # 全流程按依赖顺序编排
└── sql/
    ├── 01_ods/ddl_ods_external_tables.hql    # 12 张 ODS 外部表
    ├── 02_dwd/
    │   ├── ddl_dwd_tables.hql                # 3 事实 + 6 维度建表
    │   ├── etl_dwd_facts.hql                 # R1-R5 清洗 + 事实加载
    │   └── etl_dwd_scd2_dims.hql             # 客户/商品 SCD2 纯 Hive 拉链
    ├── 03_dws/
    │   ├── ddl_dws_tables.hql
    │   └── etl_dws.hql                       # 门店/商品/客户/退款汇总
    ├── 04_ads/
    │   ├── ddl_ads_tables.hql
    │   └── etl_ads.hql                       # KPI/门店/商品/客户价值报表
    ├── 05_dq/data_quality_checks.hql         # 主键/金额/环比/漏斗校验
    └── 06_optimization/optimization.hql      # 裁剪/合并/表属性/倾斜治理
```

## 快速开始（按顺序执行）

```bash
# 1. 下载数据集后本地预处理（仅标准库）
python shell/preprocess_csv.py --src ./raw_kaggle_csv --dst ./retail_clean_csv

# 2. 上传 HDFS
bash shell/00_upload_to_hdfs.sh ./retail_clean_csv

# 3. 一键跑全链路（也可按 docs/07 的清单逐个 .hql 执行）
bash shell/run_pipeline.sh 2026-12-14

# 4. 数据质量校验与结果验证
hive --hivevar biz_date=2026-12-14 -f sql/05_dq/data_quality_checks.hql
```

## 关键设计一览

| 主题 | 方案 |
| --- | --- |
| 分层 | ODS（外部表/CSV 原文）→ DWD（ORC+Snappy 明细事实+拉链维）→ DWS（公共汇总）→ ADS（报表） |
| 事实表 | 订单明细、支付、退款三张事务事实表，dt 业务日期分区 |
| 维度表 | 客户/商品 SCD2 拉链（纯 Hive 三段式 FULL OUTER 比对，无 MERGE 依赖）；门店/类目/供应商/促销 SCD1 |
| 指标口径 | GMV/净 GMV、有效订单、退款金额、回款金额、客单价、退款率、环比，统一定义在 docs/01 |
| 清洗 | 主键去重、空值归一、金额合法性、类型转换、代理日期（payments/returns 无日期字段） |
| 安全与幂等 | 全部 INSERT OVERWRITE 可重跑；外部表 DROP 不删原文；无任何 DROP/DELETE 数据操作 |
| 引擎 | 标准 Hive SQL（MR/Tez 均可），不使用 Spark |
