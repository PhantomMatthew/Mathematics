# 知识体系种子数据格式规范

> 版本：v1.0
> 上位文档：`ARCHITECTURE.md` §10。本文档定义知识点树 / 脉络边种子数据的**源文件格式、校验规则、导入管线与运营流程**。
> 原则：种子数据是**内容工程资产**，人可读写、Git 管理、机器严格校验、导入幂等。

## 目录

1. [总体设计](#1-总体设计)
2. [目录结构](#2-目录结构)
3. [知识点文件格式（kp-*.yaml）](#3-知识点文件格式)
4. [边文件格式（edges-*.yaml）](#4-边文件格式)
5. [编码规则（code）](#5-编码规则)
6. [校验规则](#6-校验规则)
7. [导入管线](#7-导入管线)
8. [LLM 辅助标注流程](#8-llm-辅助标注流程)
9. [版本与发布](#9-版本与发布)

---

## 1. 总体设计

```
人维护 YAML（Git 仓库，本仓库 /seed 目录）
  → CI 校验（结构 / 引用 / 防环 / 配额）
  → 导入工具（Go，seedctl）生成 SQL 迁移或直写库
  → knowledge-svc 的 schema，catalog 全局版本号 +1
  → 客户端经 sync catalog 域下行（SYNC_PROTOCOL.md §5.3）
```

关键决策：
- **YAML 为源，SQL 为产物**。运营只改 YAML，禁止手改库
- 知识点用**稳定业务编码 `code`** 互相引用（YAML 里不用数据库自增 ID），导入时解析为 `knowledge_points.id`
- 导入**幂等**：同一版本重复导入结果一致（upsert by code）

## 2. 目录结构

```
seed/
├─ README.md                       # 本文件链接 + 运营操作手册
├─ math/
│   ├─ junior-rjb/                 # 学科/教材版本（人教版初中）
│   │   ├─ meta.yaml               # 版本元信息
│   │   ├─ kp-grade7.yaml          # 按年级分文件，单文件 ≤ 300 个知识点
│   │   ├─ kp-grade8.yaml
│   │   ├─ kp-grade9.yaml
│   │   └─ edges.yaml              # 该版本全部脉络边
│   └─ senior-rjb/                 # 高中人教版（后续）
└─ physics/ ...                    # 其他学科（后续）
```

## 3. 知识点文件格式

```yaml
# kp-grade9.yaml
subject: math                      # 精确对应 subjects.name（不是固定数字 ID）
curriculum: junior-rjb             # 教材版本，对应 meta.yaml
points:
  - code: math.junior.9.2.1        # 稳定编码，见 §5
    name: 一元二次方程
    level: 3                       # 1章 2节 3知识点
    parent: math.junior.9.2        # 父节点 code（level 1 节点省略）
    grade_range: [9, 9]
    sort_order: 10
    summary: 形如 ax²+bx+c=0（a≠0）的方程，是初中代数的核心工具。
    detail:
      formulas:
        - "x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}"
        - "\\Delta = b^2 - 4ac"
      examples:
        - "解方程 x² - 5x + 6 = 0"
    aliases: [一元二次方程式]        # 检索/OCR 打标辅助

  - code: math.junior.9.2          # level 2（节）示例
    name: 一元二次方程
    level: 2
    parent: math.junior.9
    sort_order: 20

  - code: math.junior.9            # level 1（章）示例
    name: 代数
    level: 1
    sort_order: 10
```

字段约束：

| 字段 | 必填 | 约束 |
|---|---|---|
| code | ✅ | 全库唯一，符合 §5 编码规则，**发布后永不改**（改名改 name，不改 code） |
| name | ✅ | ≤ 50 字 |
| level | ✅ | 1~3，父子 level 必须恰好差 1 |
| parent | level≥2 必填 | 必须引用同文件或其他文件中已定义的 code |
| grade_range | level 3 必填 | [起始年级, 结束年级]，1~12 |
| sort_order | ✅ | 同级内排序 |
| summary | level 3 必填 | ≤ 200 字，一句话定义 |
| detail.formulas | 可选 | LaTeX 语法，导入时用 LaTeX 解析器冒烟校验 |
| aliases | 可选 | ≤ 5 个 |

## 4. 边文件格式

```yaml
# edges.yaml
edges:
  - from: math.junior.8.4.2        # 因式分解
    to:   math.junior.9.2.1        # 一元二次方程
    type: PREREQUISITE             # PREREQUISITE | RELATED | EXTENDS
    weight: 1.0                    # 依赖强度 0.5~1.0，诊断排序用
    source: MANUAL                 # MANUAL | LLM_SUGGESTED
    reviewed_by: zhang.laoshi      # source=MANUAL 时必填（审核人）
    note: 求根公式推导与解法均依赖因式分解

  - from: math.junior.7.3.1        # 平方根
    to:   math.junior.9.2.1
    type: PREREQUISITE
    weight: 0.8
    source: LLM_SUGGESTED          # 未审核状态：导入为草稿，不上 C 端
```

约束：
- `from` / `to` 必须是 level 3 知识点（边只挂在叶子级，章/节不参与脉络）
- 禁止自环；PREREQUISITE 边**全图禁止成环**（导入时拓扑排序验证）
- `source=LLM_SUGGESTED` 的边导入为 `reviewed=false`，客户端查询一律过滤
- 历史 `reviewed_by: ai-draft-pending-teacher-review` 是待审占位符，即使 source 为 MANUAL 也导入为 `reviewed=false`；重新 apply 会撤销旧审核标记并同步下发删除
- 同 (from, to, type) 唯一

## 5. 编码规则

```
{subject}.{学段}.{层级路径}
math.junior.9.2.1
 │      │    │ │ └─ level 3 知识点序号
 │      │    │ └─── level 2 节序号
 │      │    └───── level 1 章（按年级编号：7/8/9）
 │      └───────── 学段：primary / junior / senior
 └─────────────── 学科：math / physics / chemistry ...
```

- 全部小写，只允许 `[a-z0-9.]`
- **教材版本段**：默认版本 rjb（人教版）code 不变，如 `math.junior.9.2.1`；其他版本在学段后加版本简称段（纯小写字母），如北师大版 `math.junior.bsd.9.2.1`（curriculum 为 `junior-bsd`）。校验器同时接受两种形式，且仍强制全局唯一，学段/学科前缀须与 meta.yaml 一致
- 序号段内允许跳号（预留插入位：用 10/20/30 而非 1/2/3）
- 跨学段依赖（如高中知识点依赖初中知识点）直接引用对方 code，边文件不限同学段

K12 学段使用 `primary`（1–6）、`junior`（7–9）、`senior`（10–12）。
`grade_range` 是闭区间，必须在 1–12 内递增，且属于本教材声明的学段。
现有初中 code 永不改名；新增通用草稿使用 `primary-framework` /
`junior-framework` / `senior-framework`，知识点带 `.framework.` 版本段。
框架 meta 的 name 标明“待审核”、publisher 留空、version 使用 `-draft`，
不声称与某出版社教材逐章对应；年级分配需由教师按实际课程审定。
新增 AI 起草边使用 `source: LLM_SUGGESTED`，不能用虚构审核人标为 MANUAL。

## 6. 校验规则（CI 强制）

seed 仓库或本仓库 CI 中运行 `seedctl validate ./seed`：

| # | 规则 | 级别 |
|---|---|---|
| 1 | YAML 结构与字段约束（§3/§4 表格） | error |
| 2 | code 全库唯一、格式合法 | error |
| 3 | parent 引用存在、level 差恰为 1 | error |
| 4 | 树无孤儿（level>1 必有 parent 链到 level 1） | error |
| 5 | PREREQUISITE 边无环（拓扑排序） | error |
| 6 | 边的两端必须是 level 3 | error |
| 7 | summary ≤ 200 字、formulas LaTeX 可解析 | warning |
| 8 | 单个学科 × 教材版本知识点总数 ≤ 600（性能预算，不限制全 K12 目录规模） | warning |
| 9 | 每个 level 3 知识点至少 1 条出/入边（孤立知识点提示） | warning |
| 10 | 与库中已发布版本 diff：code 不允许消失（只允许废弃标记） | error |

## 7. 导入管线

```bash
seedctl validate ./seed                    # 校验
seedctl coverage ./seed                    # 课程/年级覆盖 JSON；不足时非零退出
seedctl diff     ./seed --env staging      # 与目标库 diff 预览
seedctl apply    ./seed --env staging      # 幂等导入
```

导入行为：
- `knowledge_points` / `knowledge_edges` 按 code / (from,to,type) **upsert**
- 废弃知识点：YAML 中标记 `deprecated: true`（而非删除行），导入为软标记，客户端置灰但历史错题关联保留
- 有实际变更的 apply 才递增 `catalog_meta.version` 并记录 catalog 日志；重复导入无变更时不推进版本
- 导入在**单事务**中完成，失败整体回滚
- DB 侧需要的小改动：`knowledge_points` 增加 `code VARCHAR(50) UNIQUE NOT NULL`、`deprecated BOOLEAN NOT NULL DEFAULT false`；`knowledge_edges` 增加 `source VARCHAR(20) DEFAULT 'MANUAL'`、`reviewed BOOLEAN NOT NULL DEFAULT true`、`reviewed_by VARCHAR(50)`（纳入 v1.1 DDL 补丁）

## 8. LLM 辅助标注流程

对应 `suggest_edges` 任务类型（ARCHITECTURE.md §9.2 路由表）：

```
1. 运营运行 seedctl suggest --to math.junior.9.2.1
   → 工具组装候选前置集（低年级 level 3 知识点清单）→ llm-gateway
   → LLM 输出建议边 + 理由（JSON，按 prompt 模板 kp_edge_suggest 的版本化 schema）
2. 工具把建议写入 edges.yaml 工作分支，source=LLM_SUGGESTED，note=模型理由
3. 人工在 PR 中审核：采纳 → 改 source=MANUAL + reviewed_by；拒绝 → 删除行
4. 合并后 CI 校验 → apply
```

知识点 summary / formulas 的起草同理（`kp_content_draft` 模板）。框架草稿可明确标注后导入试用，但**未经人审不得声明为正式内容**；关系边必须逐条审核后才能进入权威脉络与诊断，不能以待审占位符冒充审核人。

## 9. 版本与发布

- `meta.yaml` 记录：`curriculum`、`name`、`publisher`、`stage`（primary/junior/senior）、`version`、`based_on`、`maintainers`，以及以下发布字段；seedctl apply 据此 upsert `curricula` 行并给知识点写 `curriculum_id`（无 meta.yaml 的旧目录仍可由 kp 头部 curriculum 合成，仅告警）。
- `grade_min` / `grade_max` 是本课程实际适用年级，省略时使用学段范围；叶子节点必须落在此范围内。小学英语/信息科技框架声明 3–6，不以“学段覆盖”冒充 1–6 年级全部开课。
- `course_scope` 为 core / required / elective / mixed，默认 core；具体课程编排需按本地课标审定。
- `review_status` 为 draft / unreviewed / reviewed；省略时 `-draft` 版本为 draft，其他为 unreviewed。reviewed 必须提供非草稿 `version`、非空 `reviewed_by` 和 RFC3339 `reviewed_at`。课程审核状态不替代逐条边审核。
- 应用迁移 `000033` 后，上述字段持久化于 `curricula.metadata`，并作为 JSON 对象同步给客户端。元数据单独变更也推进 catalog 版本，不改变教材/知识点 ID 或历史错题。
- 根目录 `coverage.yaml` 定义 `scope` 与 `curricula` 列表，每项包含 subject、curriculum、grade_min、grade_max、min_concepts_per_grade 和可选 notes。仅计未废弃 level 3 概念，逐年核验下限；报告明确区分结构覆盖与内容审核。跨学段草稿边可独立存于 `bridges/edges*.yaml`。
- 可选 `mappings.yaml`（与 meta.yaml 同目录，跨教材版本等价映射，owner 为本目录的版本）：

```yaml
mappings:
  - { from: math.junior.bsd.9.2.1, to: math.junior.9.2.1, relation: EQUIVALENT, weight: 1.0 }
```

  校验：from/to 均存在且为 level 3、不得自映射、两端属不同 curriculum 且同学科、`from` 属本目录版本、relation ∈ EQUIVALENT|PARTIAL、weight ∈ (0,1]（缺省 1.0）、A→B 与 B→A 视为重复。apply 幂等 upsert，被 --prune 删除的知识点其映射一并清理
- catalog 全局版本号（库内自增）与 Git tag 对应：`seed/math-junior-rjb/v3` → apply 后记录映射，便于回溯「某版客户端数据对应哪份种子」
- 首批目标：**初中数学（人教版）**，约 300~500 个 level 3 知识点 + 800~1200 条 PREREQUISITE 边，排期建议 2~3 人周（含 LLM 辅助）


## 10. 竞赛轨道与受控标签

`seed/competition/<subject>/<track>/` 存放 `meta.yaml`、`kp-framework.yaml` 和 `edges.yaml`，`seed/competition/tags.yaml` 统一维护赛事与专题词表。轨道节点与课内知识点分开同步为 `competition_track` / `competition_node` / `competition_edge`，不混入普通知识树。

```yaml
track: math-olympiad
name: 数学竞赛知识框架（待审核）
version: 0.1.0-draft
review_status: draft
levels:
  - {code: junior-league, name: 初中数学联赛, sort_order: 20, stages: [junior]}
```

- 五科轨道代码分别为 `math-olympiad`、`physics-olympiad`、`chemistry-olympiad`、`biology-olympiad`、`information-olympiad`。节点仍分三级，第三级必须声明 `competition_level`；等级及学段须在 meta 中定义。竞赛边可引用课内知识点，并标记 `crosses_curriculum`。
- 标签 code 形如 `contest.math.cmo` / `topic.math.algebra`，facet 与 code 前缀必须一致。`organizer` 只说明主办方，不表示合作或授权；`whitelist_years` 为空表示未登记任何年份的真题授权，不能用空数组暗示全部年份可用。
- 轨道和标签支持 diff/apply；prune 轨道只弃用，不删除历史关联。已被内容提议引用的标签不能经 prune 静默消失。
- `review_status=draft/unreviewed` 是默认状态，只有真实审核人、非草稿版本和审核时间齐全才可标 `reviewed`。竞赛等级是内容组织位置，不冒充官方分级或考纲。
- 题库正文不在种子中伪造为已审核内容。运营授权包由 `contentctl validate/import` 导入待审修订，教练与学生投稿另走独立审核发布。
