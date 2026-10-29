# PaddleOCR sidecar（services/ocr/sidecar，契约见 server.py 头注释）。
# CPU 基础镜像；GPU 推理换 paddlepaddle/paddle:*-gpu-cuda*-cudnn* tag 并在 compose 里加 GPU 预留。
FROM paddlepaddle/paddle:3.2.0

WORKDIR /app

COPY requirements.txt .
# 基础镜像已带 paddlepaddle，pip 命中同版本约束即跳过重装
RUN pip install --no-cache-dir -r requirements.txt

COPY server.py .

# PaddleX 模型缓存：首次运行下载数 GB，compose 挂 volume 持久化，重建容器不重复下载
VOLUME /root/.paddlex

ENV PADDLE_PIPELINE=PP-StructureV3
EXPOSE 8900

# 单 worker：推理已在 server.py 内串行化（_infer_lock），多 worker 只会加倍内存/模型副本
CMD ["uvicorn", "server:app", "--host", "0.0.0.0", "--port", "8900"]
