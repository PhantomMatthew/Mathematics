# export-svc

错题本 / 错题再测试卷导出服务。任务队列为 `export_jobs` 表（SKIP LOCKED 认领），
产物为 PDF（公式真排版）；渲染失败降级为打印友好 HTML。

## 渲染引擎

- `EXPORT_RENDERER=typst|gofpdf`（缺省 `typst`）：typst 排版引擎（`internal/render/typst.go`），
  LaTeX 公式经 `internal/render/latex2typst.go` 转换为 typst 数学语法真排版
- 降级链：typst（二进制缺失/编译失败）→ gofpdf（现状保留）→ 打印友好 HTML，均不阻断导出
- typst 二进制：`TYPST_BIN` 指定，缺省 PATH 查找（`brew install typst`）
- 错误隔离：单个公式转换失败/typst 编译报错 → 该公式按 LaTeX 源码排印（等宽字体框），
  不拖垮整份文档
- 中文字体复用 fontdl 下载的 Noto Sans SC（`typst compile --font-path` 指向字体目录）

## 中文字体

PDF 渲染（`internal/render`）经 gofpdf 内嵌 CJK TTF：

- 字体：**Noto Sans SC**（可变字重 TTF，glyf 轮廓）
- 来源：[google/fonts](https://github.com/google/fonts) 仓库 `ofl/notosanssc/NotoSansSC[wght].ttf`，
  经 jsDelivr CDN（首选）/ GitHub raw（兜底）下载
- 许可：**SIL Open Font License 1.1**（<https://openfontlicense.org>），
  允许嵌入文档分发；字体版权归属 Google / Adobe（Noto 项目）
- 落盘：`assets/fonts/NotoSansSC-Regular.ttf`（运行时自动下载，已存在则跳过；
  手动拉取：`sh assets/download_font.sh` 或 `go generate ./services/export/internal/fontdl`）
- 配置：`EXPORT_FONT_PATH` 覆盖字体路径；下载失败降级 HTML 产物并记日志，不阻断导出

## 事件触发

`CreateExport` 落库同事务经 outbox 发 `export.requested`（topic 常量见 `internal/events`），
worker 以消费组 `export-svc` 订阅并立即认领渲染；30s 轮询保留为兜底（事件丢失/未配 Kafka 时仍收敛）。
