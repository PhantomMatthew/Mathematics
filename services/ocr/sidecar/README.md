# PaddleOCR sidecar

ocr-svc 的自托管 OCR 推理服务：Mathpix 的开源替代，同时服务 toB 私有化场景（数据不出内网、无第三方凭证）。错题照片是「文字+公式混排」，默认用 PaddleOCR 的版面解析管线 **PP-StructureV3**（而非纯公式模型），`PADDLE_PIPELINE` 环境变量可换成 `PaddleOCR-VL` 等 paddleocr 包内其他管线类名。

## 契约（与 Go provider 配对）

`POST /ocr`

- 请求：`{"image_url": "..."}` **或** `{"image_b64": "<base64>"}`（二选一）
- 200：`{"text": "...", "latex": "..."}` —— text=纯文本（公式剔除），latex=识别出的 LaTeX（多个公式换行串联）
- 400：`{"error": "..."}` 输入非法；500：`{"error": "..."}` 推理/拉图失败（Go 侧按可重试处理）

**取舍**：Go provider（`services/ocr/internal/provider/paddleocr.go`）恒用 `image_b64` —— 任务表里的 `image_url` 实为对象存储 object_key（客户端写 `content.images` 的就是 STS 返回的 key），引用解析与存储凭证都留在 Go 侧，sidecar 保持无凭证、无存储依赖；`image_url` 直通仅用于脱离 ocr-svc 的调试/直测。

契约由 Go 侧 httptest 测试锁定（`services/ocr/internal/provider/paddleocr_test.go`）；sidecar 本体因 paddlepaddle 体积（数 GB）未在本机完整验证，`server.py` 仅过 `python3 -m py_compile`。**注意**：`_extract()` 对 PP-StructureV3 输出字段（`parsing_res_list` 的 `block_label`/`block_content`）做了防御式取值，升级 paddleocr 小版本后需核对实际输出。

## 环境变量

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `PADDLE_PIPELINE` | `PP-StructureV3` | paddleocr 管线类名（如 `PaddleOCR-VL`） |
| `PADDLE_DEVICE` | （paddleocr 自选） | `cpu` / `gpu` 等 |
| `PORT` | `8900` | 仅 `python server.py` 直跑时生效 |
| `OCR_SIDECAR_TOKEN` | 空（不鉴权） | 共享令牌：非空时 `/ocr` 要求 `X-OCR-Sidecar-Token` 头匹配（常量时间比较），`/healthz` 豁免。**跨主机/容器部署必须配置**，并与 ocr-svc 侧同名环境变量保持一致——sidecar 无其他访问控制，`image_url` 直通拉图是现成的 SSRF 通道，绝不能裸露在网络上 |

模型加载失败即启动退出（不半死不活）；首次运行下载模型到 `/root/.paddlex`（容器内挂 volume）。

## 本机跑

```bash
cd services/ocr/sidecar
pip install -r requirements.txt   # paddlepaddle 数 GB，建议单独 venv
uvicorn server:app --port 8900    # 首次启动会下载模型
curl -X POST localhost:8900/ocr -H 'Content-Type: application/json' \
  -d '{"image_url": "https://example.com/problem.png"}'
```

## Docker 跑

```bash
docker build -t paddleocr-sidecar services/ocr/sidecar
docker run -d --name paddleocr -p 8900:8900 \
  -v paddleocr-models:/root/.paddlex paddleocr-sidecar
```

或走 compose profile（默认不起，见 `deploy/compose/docker-compose.yml`）：

```bash
docker compose -f deploy/compose/docker-compose.yml --profile paddleocr up -d paddleocr
```

纯 CPU 可跑，建议 4C8G；GPU 推理换 Dockerfile 基础镜像为 `paddlepaddle/paddle:*-gpu-*` tag。

## 与 devstack 组合

devstack 默认仍是 mock provider，不用改 `scripts/devstack.sh`。起 sidecar 后重启 ocr-svc 即可切换：

```bash
# 对象存储为 s3 模式时，ocr-svc 还需 OBJECT_STORAGE=s3 + S3_* 才能按 object_key 取图
OCR_PROVIDER=paddleocr PADDLEOCR_ENDPOINT=http://localhost:8900/ocr \
  go run ./services/ocr/cmd
```
