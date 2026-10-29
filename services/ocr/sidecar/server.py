"""PaddleOCR sidecar：ocr-svc 的自托管 OCR 推理服务（Mathpix 开源替代 / toB 私有化通道）。

契约（与 services/ocr/internal/provider/paddleocr.go 配对，由 Go 侧 httptest 锁定）：

    POST /ocr
      请求：{"image_b64": "<base64>"}（唯一入口；图片引用解析与对象存储凭证都留在
            Go 侧。曾有的 image_url 直通入口已删除——它要求 sidecar 主动拉图，是现成的
            SSRF 通道，与其做 scheme/内网 IP 校验不如直接移除：Go provider 恒用 image_b64，
            该入口仅供调试却长期暴露攻击面）
      200： {"text": "...", "latex": "..."}   text=纯文本（公式剔除），latex=识别出的
            LaTeX（多个公式换行串联，无公式为空串）
      400： {"error": "..."}  输入非法（字段缺失/b64 无法解码/图过大）
      500： {"error": "..."}  推理失败（Go 侧按可重试处理）
    GET /healthz → {"status": "ok", "pipeline": "<name>"}

错题照片是「文字+公式混排」场景，默认用版面解析管线 PP-StructureV3 而非纯公式模型；
env PADDLE_PIPELINE 可换成 paddleocr 包内其他管线类名（如 PaddleOCR-VL）。
模型加载失败在启动期直接抛错退出（lifespan raise → uvicorn 退出），不半死不活。
首次运行下载模型到 ~/.paddlex（容器内挂 volume 持久化）。

鉴权：env OCR_SIDECAR_TOKEN 非空时，/ocr 要求请求头 X-OCR-Sidecar-Token 匹配
（hmac 常量时间比较；/healthz 豁免供探活）。空 token = 不鉴权，仅限同机回环调试；
跨主机/容器部署必须配置并与 ocr-svc 侧保持一致——sidecar 无其他访问控制，
绝不能裸露在网络上。
"""

import base64
import binascii
import hmac
import os
import tempfile
import threading
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel

PIPELINE_NAME = os.getenv("PADDLE_PIPELINE", "PP-StructureV3")
MAX_IMAGE_BYTES = 10 * 1024 * 1024  # 与网关上传上限一致
SIDECAR_TOKEN = os.getenv("OCR_SIDECAR_TOKEN", "")  # 空 = 不鉴权（仅同机回环调试）

# 版面块标签 → 归属：公式块内容即 LaTeX；文本块进纯文本（公式从 text 剔除）
_FORMULA_LABELS = {"formula", "display_formula", "inline_formula", "equation"}
_SKIP_LABELS = {"table", "figure", "chart", "seal", "image"}  # 非文字非公式块

_pipeline = None
_infer_lock = threading.Lock()  # paddle 推理非线程安全，串行化


def _load_pipeline():
    """按 PADDLE_PIPELINE 实例化管线类；失败抛错（启动即失败，不起半死服务）。"""
    import paddleocr  # 重依赖，仅启动期加载一次

    cls = getattr(paddleocr, PIPELINE_NAME, None)
    if cls is None:
        raise RuntimeError(
            f"未知管线 PADDLE_PIPELINE={PIPELINE_NAME!r}：paddleocr 包中不存在该类"
        )
    kwargs = {}
    if device := os.getenv("PADDLE_DEVICE"):  # 缺省让 paddleocr 自己选（cpu）
        kwargs["device"] = device
    return cls(**kwargs)


@asynccontextmanager
async def lifespan(app: FastAPI):
    global _pipeline
    _pipeline = _load_pipeline()  # 模型缺失/下载失败 → raise → uvicorn 退出
    yield


app = FastAPI(title="paddleocr-sidecar", lifespan=lifespan)


@app.middleware("http")
async def sidecar_token_auth(request: Request, call_next):
    """共享令牌闸门：OCR_SIDECAR_TOKEN 非空时除 /healthz 外一律校验。"""
    if SIDECAR_TOKEN and request.url.path != "/healthz":
        provided = request.headers.get("x-ocr-sidecar-token", "")
        if not hmac.compare_digest(provided.encode(), SIDECAR_TOKEN.encode()):
            return JSONResponse(status_code=401, content={"error": "invalid sidecar token"})
    return await call_next(request)


class OcrRequest(BaseModel):
    image_b64: str | None = None


def _error(status: int, msg: str) -> JSONResponse:
    return JSONResponse(status_code=status, content={"error": msg})


def _resolve_image(req: OcrRequest) -> bytes:
    """解析输入为图片字节；输入非法抛 ValueError（→400）。"""
    if not req.image_b64:
        raise ValueError("缺少 image_b64（image_url 直通入口已因 SSRF 风险移除，请传 base64）")
    try:
        data = base64.b64decode(req.image_b64, validate=True)
    except (binascii.Error, ValueError) as e:
        raise ValueError(f"image_b64 无法解码: {e}") from e
    if not data:
        raise ValueError("image_b64 解码后为空")
    if len(data) > MAX_IMAGE_BYTES:
        raise ValueError(f"图片超过 {MAX_IMAGE_BYTES} 字节上限")
    return data


def _extract(result) -> tuple[str, str]:
    """从管线输出抽取 (text, latex)。

    PP-StructureV3 predict 返回结果列表，每项含 parsing_res_list（版面块：
    block_label + block_content）。不同 paddleocr 3.x 小版本字段可能微调，
    这里做防御式取值；若字段对不上会表现为空结果而非崩溃，升级依赖后核对此处。
    """
    texts, formulas = [], []
    for res in result or []:
        blocks = None
        if isinstance(res, dict):
            blocks = res.get("parsing_res_list")
        if blocks is None:
            blocks = getattr(res, "parsing_res_list", None)
        for blk in blocks or []:
            if isinstance(blk, dict):
                label, content = blk.get("block_label"), blk.get("block_content")
            else:
                label = getattr(blk, "block_label", None)
                content = getattr(blk, "block_content", None)
            if not content:
                continue
            label = (label or "").lower()
            if label in _FORMULA_LABELS:
                formulas.append(str(content).strip())
            elif label in _SKIP_LABELS:
                continue
            else:
                texts.append(str(content).strip())
    return "\n".join(t for t in texts if t), "\n".join(f for f in formulas if f)


@app.get("/healthz")
def healthz():
    return {"status": "ok", "pipeline": PIPELINE_NAME}


@app.post("/ocr")
def ocr(req: OcrRequest):
    try:
        data = _resolve_image(req)
    except ValueError as e:
        return _error(400, str(e))

    # 落临时文件喂给管线（predict 接受路径，避免对 cv2 图像对象的额外假设）；
    # 解码按文件头 magic bytes 识别，后缀仅作提示
    tmp = tempfile.NamedTemporaryFile(suffix=".png", delete=False)
    try:
        tmp.write(data)
        tmp.close()
        with _infer_lock:
            result = _pipeline.predict(input=tmp.name)
        text, latex = _extract(result)
        return {"text": text, "latex": latex}
    except Exception as e:
        return _error(500, f"推理失败: {e}")
    finally:
        os.unlink(tmp.name)


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=int(os.getenv("PORT", "8900")))
