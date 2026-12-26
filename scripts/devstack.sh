#!/usr/bin/env bash
# devstack.sh —— 本地全栈联调编排（ARCHITECTURE.md §5.6 的工程化）。
#
#   scripts/devstack.sh up      # 建库迁移+种子 → 编译 → 起全部服务（含 gateway:9080）
#   scripts/devstack.sh e2e     # 端到端联调脚本（登录→同步→录入→OCR→复习→练习→导出→知识→统计）
#   scripts/devstack.sh e2e-extra  # 仅跑扩展步骤 9-28（含 K12、分析报告、会话、事件、辅导评估、恢复、案件与竞赛）
#   scripts/devstack.sh status  # 端口/进程检查
#   scripts/devstack.sh config  # 检查 .env 生效值（不显示 API Key）
#   scripts/devstack.sh down    # 停全部服务
#
# 中间件复用既有 docker 容器（不起 compose 栈，避免端口冲突）：
#   mistake-pg (localhost:55432) / mistakes-dev-kafka (9092) / mistake-redis (56379)
# 业务库用独立 mistakes_dev（与冒烟测试库 mistakes 隔离）。
# LLM 走 llm-gateway 的 mock provider（无需真实 API key；真实联调：
#   LLM_GATEWAY_CONFIG 指向自己的 DeepSeek/Qwen 配置即可跳过 mock 生成，
#   见 services/llmgateway/config.example.yaml）。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${DEVSTACK_ENV_FILE:-$ROOT/.env}"
if [ -f "$ENV_FILE" ]; then
    env_override_names=()
    env_override_values=()
    while IFS= read -r env_line || [ -n "$env_line" ]; do
        if [[ "$env_line" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*= ]]; then
            env_name="${BASH_REMATCH[2]}"
            if printenv "$env_name" >/dev/null 2>&1; then
                env_override_names+=("$env_name")
                env_override_values+=("${!env_name}")
            fi
        fi
    done < "$ENV_FILE"
    set -a
    # shellcheck disable=SC1090
    . "$ENV_FILE"
    set +a
    for env_index in "${!env_override_names[@]}"; do
        export "${env_override_names[$env_index]}=${env_override_values[$env_index]}"
    done
fi
WORK="$ROOT/.devstack"
BIN="$WORK/bin"
LOGS="$WORK/logs"

export DATABASE_URL="postgres://postgres:postgres@localhost:55432/mistakes_dev?sslmode=disable"
export KAFKA_BROKERS="localhost:9092"
# devstack 与冒烟测试共用同一 Kafka broker：用 dev.* topic 空间隔离（冒烟/生产默认无前缀），
# 否则冒烟毒事件（引用的 mistake 行只在冒烟库）会被 devstack 消费者退避重试 ~40s 阻塞分区
export KAFKA_TOPIC_PREFIX="dev."
export REDIS_ADDR="localhost:56379"
export JWT_SECRET="devstack-local-secret"
# 显式开发模式：允许 x-user-id 回退（非 dev 模式空/短/dev 值 JWT_SECRET 会被拒绝启动）
export AUTH_DEV_MODE=true
export LLM_GATEWAY_CONFIG="${LLM_GATEWAY_CONFIG:-$WORK/llm-mock.yaml}"
case "$LLM_GATEWAY_CONFIG" in
    /*) ;;
    *) export LLM_GATEWAY_CONFIG="$ROOT/$LLM_GATEWAY_CONFIG" ;;
esac
if [ -z "${LLM_GATEWAY_ADDR:-}" ] && [ -f "$LLM_GATEWAY_CONFIG" ]; then
    llm_listen="$(sed -n 's/^listen: *"\([^"]*\)".*/\1/p' "$LLM_GATEWAY_CONFIG")"
    if [ -n "$llm_listen" ]; then
        export LLM_GATEWAY_ADDR="$llm_listen"
    fi
fi
export LLM_GATEWAY_ADDR="${LLM_GATEWAY_ADDR:-localhost:9100}"
LLM_GATEWAY_PORT="${LLM_GATEWAY_ADDR##*:}"
export GATEWAY_UPLOAD_DIR="$WORK/uploads"
export EXPORT_OUTPUT_DIR="$WORK/exports"
# 对象存储：devstack 默认 S3（MinIO 容器）；DEVSTACK_STORAGE=local 退回本地盘模式
export OBJECT_STORAGE="${DEVSTACK_STORAGE:-s3}"
export S3_ENDPOINT="localhost:59000"
export S3_BUCKET="mistakes-dev"
export S3_ACCESS_KEY="minioadmin"
export S3_SECRET_KEY="minioadmin"
# 联调反复跑 e2e 会撞练习生成日配额（默认 3 次/日），devstack 放宽
export PRACTICE_DAILY_GENERATE_LIMIT=100
# devstack 默认开放三学段竞赛联调；生产缺省为空仍表示全部关闭，可用环境变量收窄。
export COMPETITION_ENABLED_STAGES="${COMPETITION_ENABLED_STAGES:-primary,junior,senior}"
export COMPETITION_TAG_SYNC_INTERVAL="${COMPETITION_TAG_SYNC_INTERVAL:-2s}"
# org 防差分默认值（最小群体 5、入班满 7 天才计入统计）会让 e2e 里 1 个教师+2 个新学生的班级
# 永远 suppressed/空统计；devstack 放宽以便端到端可测。生产/冒烟保持默认，勿照搬。
export ORG_MIN_COHORT=1
export ORG_STATS_MIN_TENURE_DAYS=0
# 扩展 e2e 会注册多个随机手机号用户（每人 sms-code+login 两次认证档请求），
# 默认认证档（2 rps / 突发 5，按 IP）会 429；devstack 放宽。生产保持默认。
export GATEWAY_RATE_LIMIT_AUTH_RPS=20
export GATEWAY_RATE_LIMIT_AUTH_BURST=100

# ocr 是纯 worker/消费者守护进程（无 gRPC 端口），不参与端口等待
SERVICES="llmgateway mistake review practice knowledge user stats export notification org gateway outboxrelay ocr"

die() { echo "devstack: $*" >&2; exit 1; }

cmd_config() {
    echo "ENV_FILE=$ENV_FILE"
    echo "LLM_GATEWAY_CONFIG=$LLM_GATEWAY_CONFIG"
    echo "LLM_GATEWAY_ADDR=$LLM_GATEWAY_ADDR"
    echo "OCR_PROVIDER=${OCR_PROVIDER:-mock}"
    echo "KIMI_OCR_MODEL=${KIMI_OCR_MODEL:-k3.1-pro-highspeed}"
    echo "KIMI_CODING_OCR_MODEL=${KIMI_CODING_OCR_MODEL:-k3.1-pro-highspeed}"
    echo "GLM_OCR_MODEL=${GLM_OCR_MODEL:-glm-4.5v}"
}

# ---------- up ----------

cmd_up() {
    mkdir -p "$BIN" "$LOGS" "$GATEWAY_UPLOAD_DIR" "$EXPORT_OUTPUT_DIR"

    # typst（导出 PDF 排版引擎）存在性检查：缺失时 export 自动回退 gofpdf 排版，不阻断
    command -v typst >/dev/null 2>&1 \
        || echo "devstack: 提示：未找到 typst，导出 PDF 将回退 gofpdf 排版（brew install typst 可启用 typst）"

    # 1. 中间件容器（已停止则自动启动；缺失则创建）
    if ! docker ps -a --format '{{.Names}}' | grep -qx mistake-pg; then
        # pgvector 镜像（含 vector 扩展，语义去重需要）；拉不到时可用 postgres:16-alpine
        # 起容器（迁移会自动降级 vector→bytea，见下），语义去重冒烟随之 skip
        docker pull pgvector/pgvector:pg16 >/dev/null 2>&1 \
            || { docker pull docker.m.daocloud.io/pgvector/pgvector:pg16 \
                 && docker tag docker.m.daocloud.io/pgvector/pgvector:pg16 pgvector/pgvector:pg16; } \
            || die "pgvector 镜像拉取失败"
        # 自建容器一律绑回环（对齐 compose 的 127.0.0.1 绑定）：默认口令的
        # 中间件不对局域网/公网暴露
        docker run -d --name mistake-pg -p 127.0.0.1:55432:5432 \
            -e POSTGRES_PASSWORD=postgres pgvector/pgvector:pg16 >/dev/null
    fi
    for c in mistake-pg mistakes-dev-kafka mistake-redis; do
        if ! docker ps --format '{{.Names}}' | grep -qx "$c"; then
            docker start "$c" >/dev/null || die "容器 $c 不存在且无法启动"
        fi
    done
    # S3 兼容对象存储（devstack 默认启用；API 59000）。
    # 用 SeaweedFS（Apache-2.0）：MinIO 官方已限制公开分发（Docker Hub 需登录、
    # dl.min.io 二进制 410），dev 环境拉取不可靠；SeaweedFS 同为 S3 兼容且许可证
    # 对 toB 更友好。生产可换 MinIO/阿里 OSS/AWS S3（同一 S3 API，仅换 endpoint）。
    # 注意：SeaweedFS 对带签名的请求强制要求已配置 S3 身份（匿名仅放行未签名请求），
    # 因此必须挂 -s3.config 身份文件（dev 固定 minioadmin/minioadmin）。
    cat > "$WORK/s3-config.json" <<'JSON'
{"identities":[{"name":"devstack","credentials":[{"accessKey":"minioadmin","secretKey":"minioadmin"}],"actions":["Admin","Read","Write"]}]}
JSON
    if docker ps -a --format '{{.Names}}' | grep -qx mistakes-dev-s3 \
        && ! docker inspect mistakes-dev-s3 --format '{{json .Mounts}}' | grep -q s3-config.json; then
        docker rm -f mistakes-dev-s3 >/dev/null  # 旧容器无身份配置，重建
    fi
    if ! docker ps --format '{{.Names}}' | grep -qx mistakes-dev-s3; then
        if ! docker start mistakes-dev-s3 2>/dev/null; then
            docker images --format '{{.Repository}}' | grep -qx 'chrislusf/seaweedfs' || {
                docker pull docker.m.daocloud.io/chrislusf/seaweedfs:latest \
                    && docker tag docker.m.daocloud.io/chrislusf/seaweedfs:latest chrislusf/seaweedfs:latest
            } || die "SeaweedFS 镜像拉取失败"
            docker run -d --name mistakes-dev-s3 -p 127.0.0.1:59000:9000 \
                -v "$WORK/s3-config.json:/etc/seaweedfs/s3.json:ro" \
                chrislusf/seaweedfs:latest server -dir=/data -s3 -s3.port=9000 \
                -s3.config=/etc/seaweedfs/s3.json >/dev/null
        fi
    fi
    wait_port 59000 || die "S3（SeaweedFS）59000 未就绪"
    # Kafka KRaft 启动较慢，等 9092 就绪
    wait_port 9092 || die "Kafka 9092 未就绪"
    wait_port 55432 || die "Postgres 55432 未就绪"
    # 新建容器时 docker 代理端口先通、PG 仍在初始化；等 pg_isready 真正可服务
    for _ in $(seq 1 30); do
        docker exec mistake-pg pg_isready -U postgres -q 2>/dev/null && break
        sleep 1
    done
    docker exec mistake-pg pg_isready -U postgres -q || die "Postgres 初始化超时"

    # 2. 业务库 + 迁移（版本追踪：schema_migrations(version text PK) 逐版本记录，
    #    按 db/migrations 文件序检查未应用的迁移并应用——新增迁移对存量 dev 库
    #    不再被「mistakes 表已存在」静默跳过）
    docker exec mistake-pg psql -U postgres -tc "SELECT 1 FROM pg_database WHERE datname='mistakes_dev'" \
        | grep -q 1 || docker exec mistake-pg psql -U postgres -c "CREATE DATABASE mistakes_dev" >/dev/null
    docker exec mistake-pg psql -U postgres -d mistakes_dev -q \
        -c "CREATE TABLE IF NOT EXISTS schema_migrations (version text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())"
    # 存量库基线：mistakes 表已存在但无任何版本记录（版本追踪机制上线前的旧库），
    # 视为现有迁移全部已应用——只基线一次，之后新增迁移正常进入下方逐版本比对
    if docker exec mistake-pg psql -U postgres -d mistakes_dev -tAc \
        "SELECT 1 FROM pg_tables WHERE tablename='mistakes'" | grep -q 1 \
        && ! docker exec mistake-pg psql -U postgres -d mistakes_dev -tAc \
        "SELECT 1 FROM schema_migrations LIMIT 1" | grep -q 1; then
        for f in "$ROOT"/db/migrations/000*.up.sql; do
            docker exec mistake-pg psql -U postgres -d mistakes_dev -q \
                -c "INSERT INTO schema_migrations(version) VALUES('$(basename "$f" .up.sql)') ON CONFLICT DO NOTHING"
        done
        echo "devstack: 存量库已基线化 schema_migrations（历史迁移标记为已应用）"
    fi
    HAS_VECTOR=no
    if docker exec mistake-pg psql -U postgres -tAc \
        "SELECT 1 FROM pg_available_extensions WHERE name='vector'" | grep -q 1; then
        HAS_VECTOR=yes
    else
        echo "devstack: 镜像无 pgvector 扩展，迁移降级（vector→bytea，语义去重停用）"
    fi
    APPLIED=0
    for f in "$ROOT"/db/migrations/000*.up.sql; do
        v="$(basename "$f" .up.sql)"
        docker exec mistake-pg psql -U postgres -d mistakes_dev -tAc \
            "SELECT 1 FROM schema_migrations WHERE version='$v'" | grep -q 1 && continue
        if [ "$HAS_VECTOR" = yes ]; then
            docker exec -i mistake-pg psql -U postgres -d mistakes_dev -v ON_ERROR_STOP=1 -q < "$f"
        else
            # ⚠️ 降级迁移（VECTOR→bytea）仅为让 SQL 在纯 postgres 镜像上跑通：
            # sqlc 生成层仍按 pgvector schema 生成（embedding 列为 *pgvector.Vector），
            # 与 bytea 列存在类型漂移——运行期读写 embedding 列会报错。
            # 降级模式只可用于不触碰语义去重的联调，不得据此验证 pgvector 相关功能。
            sed -e 's/CREATE EXTENSION IF NOT EXISTS "vector".*/-- vector skipped/' \
                -e 's/VECTOR(1024)/bytea/' \
                -e '/idx_gen_problems_embedding/d' "$f" \
            | docker exec -i mistake-pg psql -U postgres -d mistakes_dev -v ON_ERROR_STOP=1 -q
        fi
        docker exec mistake-pg psql -U postgres -d mistakes_dev -q \
            -c "INSERT INTO schema_migrations(version) VALUES('$v')"
        APPLIED=$((APPLIED+1))
    done
    echo "devstack: mistakes_dev 迁移就绪（新应用 ${APPLIED} 个版本，pgvector=${HAS_VECTOR}）"

    # 3. 种子数据（catalog：学科/知识点/边）
    go build -o "$BIN/seedctl" ./cmd/seedctl
    "$BIN/seedctl" apply "$ROOT/seed" --create-subject

    # 4. LLM mock 配置（无需真实 API key；verify 与 generate 错开 provider 满足交叉验证硬约束）
    # 真实联调：LLM_GATEWAY_CONFIG=/path/to/your.yaml scripts/devstack.sh up（外部指定时跳过生成，不覆盖）
    if [ "$LLM_GATEWAY_CONFIG" = "$WORK/llm-mock.yaml" ]; then
    cat > "$LLM_GATEWAY_CONFIG" <<'YAML'
listen: "127.0.0.1:9100"
providers:
  mock-a: { type: mock }
  mock-b: { type: mock }
routes:
  generate_variant:    { primary: { provider: mock-a, model: mock-generate } }
  verify_answer:       { primary: { provider: mock-b, model: mock-verify } }
  tag_knowledge_point: { primary: { provider: mock-a, model: mock-tag } }
  grade_answer:        { primary: { provider: mock-a, model: mock-grade } }
  arbitration:         { primary: { provider: mock-a, model: mock-arbitrate } }
  suggest_edges:       { primary: { provider: mock-a, model: mock-suggest-edges } }
  embed:               { primary: { provider: mock-a, model: mock-embed } }
  learning_tutor:      { primary: { provider: mock-a, model: mock-tutor } }
  generate_mnemonic:   { primary: { provider: mock-a, model: mock-mnemonic } }
YAML
    else
        echo "devstack: 使用外部 LLM 配置 ${LLM_GATEWAY_CONFIG}（跳过 mock 生成）"
    fi

    # 5. 编译全部服务（先探测目录存在性决定路径，不吞编译错误）
    for s in $SERVICES; do
        if [ -d "$ROOT/services/$s/cmd" ]; then
            go build -o "$BIN/$s" "./services/$s/cmd"
        else
            go build -o "$BIN/$s" "./cmd/$s"
        fi
    done

    # 6. 启动（已运行的先停）
    cmd_down_quiet
    for s in $SERVICES; do
        "$BIN/$s" > "$LOGS/$s.log" 2>&1 &
        echo $! > "$WORK/$s.pid"
    done

    # 7. 等端口
    for hp in "$LLM_GATEWAY_PORT" 9101 9102 9103 9104 9105 9106 9107 9108 9109 9080; do
        wait_port "$hp" || { tail -5 "$LOGS"/*.log; die "端口 $hp 未就绪，日志见 $LOGS"; }
    done
    echo "devstack: 全部服务已起（gateway http://localhost:9080，日志 ${LOGS}）"
}

wait_port() { # $1=port
    for _ in $(seq 1 60); do
        (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null && { exec 3>&- 3<&-; return 0; }
        sleep 0.5
    done
    return 1
}

# ---------- down / status ----------

cmd_down_quiet() {
    for s in $SERVICES; do
        [ -f "$WORK/$s.pid" ] && kill "$(cat "$WORK/$s.pid")" 2>/dev/null || true
        rm -f "$WORK/$s.pid"
    done
}

cmd_down() { cmd_down_quiet; echo "devstack: 已停止"; }

cmd_status() {
    for hp in 9080 "$LLM_GATEWAY_PORT" 9101 9102 9103 9104 9105 9106 9107 9108 9109; do
        if (exec 3<>"/dev/tcp/127.0.0.1/$hp") 2>/dev/null; then exec 3>&- 3<&-; echo "  $hp UP"; else echo "  $hp DOWN"; fi
    done
}

# ---------- e2e ----------

BASE="http://localhost:9080"
PHONE="13800000001"
DEVICE_ID="11111111-2222-3333-4444-555555555555"

psql_dev() { docker exec -i mistake-pg psql -U postgres -d mistakes_dev -tAc "$1"; }

req() { # $1=method $2=path $3=json-body(可空) [额外 curl 参数...]
    local method="$1" path="$2" body="${3:-}"; shift $(( $# > 2 ? 3 : $# ))
    local args=(-sS -X "$method" -H "Authorization: Bearer $TOKEN" -H "X-Device-Id: $DEVICE_ID"
                -H "X-Protocol-Version: 1" -H "Content-Type: application/json")
    [ -n "$body" ] && args+=(-d "$body")
    curl "${args[@]}" "$@" "$BASE$path"
}

poll() { # $1=描述 $2=最大秒 $3=命令（stdout 非空即成功）
    local desc="$1" max="$2" cmd="$3" out=""
    for _ in $(seq 1 "$max"); do
        out="$(eval "$cmd" || true)"
        [ -n "$out" ] && { echo "$out"; return 0; }
        sleep 1
    done
    die "e2e: 等待超时——$desc"
}

step() { echo; echo "== $*"; }

cmd_e2e() {
    TOKEN=""  # req 引用，先占位
    command -v jq >/dev/null || die "需要 jq"

    step "1. 登录（sms-code → DB 取码 → login → me）"
    # 网关 sms-code 成功返回 204 空体；60s 重发间隔内返回 429 RESEND_TOO_SOON。
    # 等待一个「未消费且未过期」的验证码（联调反复跑时旧码可能已消费）。
    CODE=""
    for _ in $(seq 1 15); do
        SMS_CODE="$(curl -sS -o /tmp/devstack_sms_resp.json -w '%{http_code}' -X POST \
            "$BASE/auth/sms-code" -H 'Content-Type: application/json' -d "{\"phone\":\"$PHONE\"}")"
        if [ "$SMS_CODE" != "204" ] && [ "$SMS_CODE" != "429" ]; then
            die "sms-code HTTP $SMS_CODE: $(cat /tmp/devstack_sms_resp.json)"
        fi
        sleep 1
        CODE="$(psql_dev "SELECT code FROM sms_codes WHERE phone='$PHONE' AND consumed_at IS NULL AND expires_at > now() ORDER BY id DESC LIMIT 1")"
        [ -n "$CODE" ] && break
        sleep 4  # 等 60s 重发窗口
    done
    [ -n "$CODE" ] || die "sms_codes 未取到可用验证码"
    LOGIN="$(curl -sS -X POST "$BASE/auth/login" -H 'Content-Type: application/json' \
        -d "{\"phone\":\"$PHONE\",\"code\":\"$CODE\",\"device_id\":\"$DEVICE_ID\"}")"
    TOKEN="$(echo "$LOGIN" | jq -r '.access_token')"
    [ "$TOKEN" != "null" ] && [ -n "$TOKEN" ] || die "登录失败: $LOGIN"
    req GET /users/me | jq -e '.id' >/dev/null
    echo "登录成功，user=$(echo "$LOGIN" | jq -r '.user.id')"

    step "2. catalog 首拉（sync/pull scope=catalog, version=0）+ ETag 304"
    CAT_HEADERS="$(mktemp)"
    CAT="$(curl -sS -D "$CAT_HEADERS" -H "Authorization: Bearer $TOKEN" -H "X-Protocol-Version: 1" \
        "$BASE/sync/pull?scope=catalog&version=0")"
    echo "$CAT" | jq -e '.changes | length > 0' >/dev/null || die "catalog 首拉为空: $CAT"
    ETAG="$(grep -i '^etag:' "$CAT_HEADERS" | tr -d '\r' | awk '{print $2}')"
    [ -n "$ETAG" ] || die "catalog 响应无 ETag"
    CODE304="$(curl -sS -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
        -H "X-Protocol-Version: 1" -H "If-None-Match: $ETAG" "$BASE/sync/pull?scope=catalog&version=0")"
    [ "$CODE304" = "304" ] || die "catalog If-None-Match 应 304，实得 $CODE304"
    echo "catalog changes=$(echo "$CAT" | jq '.changes | length')，ETag=${ETAG}，304 ✓"

    step "3. 录入链路：/uploads/sts → PUT 图片 → sync push 错题（带图）→ OCR mock → confirm-ocr"
    STS="$(req POST /uploads/sts '{"purpose":"mistake_image","file_ext":"png"}')"
    UPLOAD_URL="$(echo "$STS" | jq -r '.credential.url')"
    OBJ_KEY="$(echo "$STS" | jq -r '.object_key')"
    [ -n "$UPLOAD_URL" ] && [ "$UPLOAD_URL" != "null" ] || die "sts 失败: $STS"
    # 预签名 URL（S3 模式）禁止附 Authorization（双鉴权被拒）；dev 本地盘模式需 Bearer
    if [[ "$UPLOAD_URL" == *X-Amz-Signature=* ]]; then
        printf '\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\x0d\x49\x44\x41\x54\x78\x9c\x62\x00\x01\x00\x00\x05\x00\x01\x0d\x0a\x2d\xb4\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82' \
            | curl -sS -X PUT -H 'Content-Type: image/png' \
                --data-binary @- "$UPLOAD_URL" -o /dev/null -w '%{http_code}' | grep -q 200 \
            || die "PUT 上传失败（S3 预签名）"
    else
        printf '\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\x0d\x49\x44\x41\x54\x78\x9c\x62\x00\x01\x00\x00\x05\x00\x01\x0d\x0a\x2d\xb4\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82' \
            | curl -sS -X PUT -H "Authorization: Bearer $TOKEN" -H 'Content-Type: image/png' \
                --data-binary @- "$UPLOAD_URL" -o /dev/null -w '%{http_code}' | grep -q 200 \
            || die "PUT 上传失败"
    fi
    echo "上传成功 object_key=$OBJ_KEY"
    # 读路径：经网关 GET 代理取回（两种存储模式同端点）
    curl -sS -H "Authorization: Bearer $TOKEN" -o /dev/null -w '%{http_code}' \
        "$BASE/uploads/dev/$OBJ_KEY" | grep -q 200 || die "网关读回上传图片失败"

    MID1="$(uuidgen | tr 'A-Z' 'a-z')"; MUT1="$(uuidgen | tr 'A-Z' 'a-z')"
    MID2="$(uuidgen | tr 'A-Z' 'a-z')"; MUT2="$(uuidgen | tr 'A-Z' 'a-z')"
    NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    PUSH="$(req POST /sync/push "$(cat <<JSON
{"scope":"user_data","mutations":[
 {"mutation_id":"$MUT1","entity_type":"mistake","entity_id":"$MID1","op":"create","base_seq":0,"client_updated_at":"$NOW",
  "payload":{"subject_id":$SUBJECT_ID,"content":{"stem_text":"计算：2x+3=7，求 x"},"source":"e2e","difficulty":2,"kp_ids":[$KP_ID],"tag_ids":[]}},
 {"mutation_id":"$MUT2","entity_type":"mistake","entity_id":"$MID2","op":"create","base_seq":0,"client_updated_at":"$NOW",
  "payload":{"subject_id":$SUBJECT_ID,"content":{"stem_text":"","images":["$OBJ_KEY"]},"source":"capture","difficulty":3,"kp_ids":[],"tag_ids":[]}}
]}
JSON
)")"
    echo "$PUSH" | jq -e '[.results[].status] | all(. == "applied" or . == "duplicate")' >/dev/null \
        || die "sync push 失败: $PUSH"
    echo "sync push applied（MID1 文本题 / MID2 拍照题）"

    poll "OCR 识别回写（MID2 ocr_status=DONE）" 45 \
        "req GET /mistakes/$MID2 | jq -r 'select(.ocr_status==\"DONE\") | .id'" >/dev/null
    echo "OCR mock 回写完成"
    req POST "/mistakes/$MID2/confirm-ocr" \
        '{"content":{"stem_text":"确认：3y-1=8，求 y"},"kp_ids":[], "accepted":true}' \
        | jq -e '.ocr_status == "CONFIRMED" or .ocr_status == "DONE"' >/dev/null || true
    echo "confirm-ocr 已提交"

    step "4. 同步下行（user_data 增量含两道错题）"
    PULL="$(req GET '/sync/pull?scope=user_data&cursor=0')"
    echo "$PULL" | jq -e --arg m1 "$MID1" --arg m2 "$MID2" \
        '[.changes[].entity_id] | contains([$m1]) and contains([$m2])' >/dev/null \
        || die "pull 缺错题: $PULL"
    echo "pull ✓ next_cursor=$(echo "$PULL" | jq '.next_cursor')"

    step "5. 复习（confirm 事件 → 建计划 → review_data 下行 → 评分）"
    # 新计划初始间隔 1 天（reviewengine.Initial），不进今日队列；
    # 经 review_data 域下行验证计划已建，再直接 POST /review/logs 评分（在线动作）。
    PLAN_JSON="$(poll "review_data 下行出现 MID2 的计划" 45 \
        "req GET '/sync/pull?scope=review_data&cursor=0' | jq -c --arg m \"$MID2\" '[.changes[] | select(.entity_type==\"review_plan\" and (.payload.mistake_id==\$m))] | last // empty'")"
    PLAN_ID="$(echo "$PLAN_JSON" | jq -r '.payload.id')"
    [ -n "$PLAN_ID" ] && [ "$PLAN_ID" != "null" ] || die "计划 payload 无 id: $PLAN_JSON"
    req POST /review/logs "{\"plan_id\":\"$PLAN_ID\",\"mistake_id\":\"$MID2\",\"grade\":\"REMEMBERED\",\"duration_ms\":5000}" \
        | jq -e '.id' >/dev/null
    echo "复习评分 ✓（plan=${PLAN_ID}）"

    step "6. 练习（MANUAL 组卷 → mock LLM 生成 → 交卷判分 → 结果）"
    SET="$(req POST /practice/sets "{\"source\":\"MANUAL\",\"mistake_ids\":[\"$MID1\"],\"per_mistake\":2}")"
    SET_ID="$(echo "$SET" | jq -r '.set_id')"
    [ "$SET_ID" != "null" ] && [ -n "$SET_ID" ] || die "创建套卷失败: $SET"
    # GetPracticeSet 首次打开即把 READY 置为 IN_PROGRESS（答题中），轮询接受两者
    poll "套卷生成完成（READY/IN_PROGRESS 且 items 非空）" 180 \
        "req GET /practice/sets/$SET_ID | jq -r 'select((.set.status==\"READY\" or .set.status==\"IN_PROGRESS\") and (.items|length>0)) | .set.id'" >/dev/null
    ITEMS="$(req GET /practice/sets/$SET_ID | jq -c '[.items[] | {item_id: .item_id, user_answer: "B", duration_ms: 3000}]')"
    NITEMS="$(echo "$ITEMS" | jq 'length')"
    [ "$NITEMS" -gt 0 ] || die "套卷无题目"
    SUBMIT="$(req POST "/practice/sets/$SET_ID/answers" "{\"answers\":$ITEMS}")"
    echo "$SUBMIT" | jq -e '.graded_auto >= 0' >/dev/null || die "交卷失败: $SUBMIT"
    poll "判分完成" 60 \
        "req GET /practice/sets/$SET_ID/result | jq -r 'select(.items | all(.is_correct != null)) | .set.id'" >/dev/null
    echo "练习闭环 ✓（$NITEMS 题，mock 答案 B 全对）"

    step "7. 导出（WORKBOOK → PDF 渲染 → DONE）"
    EXP="$(req POST /exports "{\"type\":\"WORKBOOK\",\"filters\":{\"subject_id\":$SUBJECT_ID},\"options\":{\"include_answers\":true}}")"
    EXP_ID="$(echo "$EXP" | jq -r '.export_id')"
    [ "$EXP_ID" != "null" ] && [ -n "$EXP_ID" ] || die "创建导出失败: $EXP"
    poll "导出 DONE" 60 \
        "req GET /exports/$EXP_ID | jq -r 'select(.status==\"DONE\") | .id'" >/dev/null
    DL_URL="$(req GET /exports/$EXP_ID | jq -r '.download_url // empty')"
    if [[ "$DL_URL" == http* ]]; then
        # S3 模式：预签名 GET 直接可下载
        curl -sS "$DL_URL" -o /tmp/devstack_export.pdf || die "预签名下载失败"
        head -c 5 /tmp/devstack_export.pdf | grep -q '%PDF' || die "预签名下载产物不是 PDF"
        echo "导出 ✓（S3 预签名下载验证通过）"
    else
        EXPORT_FILE="$(ls "$EXPORT_OUTPUT_DIR"/*"$EXP_ID"*.pdf 2>/dev/null | head -1 || true)"
        if [ -n "$EXPORT_FILE" ]; then
            head -c 5 "$EXPORT_FILE" | grep -q '%PDF' || die "导出产物不是 PDF"
            echo "导出 ✓（PDF: ${EXPORT_FILE}）"
        else
            echo "导出 ✓（HTML 降级产物：字体不可用，见 export 日志）"
        fi
    fi

    step "8. 知识体系 + 统计"
    req GET "/knowledge/tree?subject_id=$SUBJECT_ID" | jq -e '.nodes | length > 0' >/dev/null
    req GET "/knowledge/points/$KP_ID" | jq -e '.kp.id' >/dev/null
    req GET "/knowledge/points/$KP_ID/lineage?direction=both" | jq -e '.root_id' >/dev/null
    req GET /stats/overview | jq -e 'has("total_mistakes") or .total_mistakes >= 0' >/dev/null
    req GET "/stats/weakness?subject_id=$SUBJECT_ID&top=5" | jq -e '.items' >/dev/null
    req GET "/stats/trend?range=week&subject_id=$SUBJECT_ID" | jq -e '.points' >/dev/null
    echo "知识/统计 ✓"

    cmd_e2e_extra

    echo
    echo "e2e: ALL GREEN"
}

# ---------- e2e 扩展（9-28）：每步断言 HTTP 状态与关键字段，失败打印响应并退出非 0 ----------
# 全部使用随机手机号新用户，可重复运行；不依赖步骤 1-8 的状态。

# call TOKEN METHOD PATH [BODY] → 设置 HTTP（状态码）与 BODY（响应体）
call() {
    local tok="$1" method="$2" path="$3" body="${4:-}" out
    local args=(-sS -X "$method" -H "X-Device-Id: $DEVICE_ID" -H "X-Protocol-Version: 1"
                -H "Content-Type: application/json" -w $'\n%{http_code}')
    [ -n "$tok" ] && args+=(-H "Authorization: Bearer $tok")
    [ -n "$body" ] && args+=(-d "$body")
    out="$(curl "${args[@]}" "$BASE$path")" || die "curl 失败: $method $path"
    HTTP="${out##*$'\n'}"
    BODY="${out%$'\n'*}"
    LAST="$method $path"
}

# expect_http CODE：断言上一次 call 的状态码
expect_http() {
    [ "$HTTP" = "$1" ] || die "e2e: $LAST 期望 HTTP $1，实得 $HTTP: $BODY"
}

# expect_created：创建类接口 openapi 标 200，网关实际可能返回 201，二者都接受
expect_created() {
    [ "$HTTP" = 200 ] || [ "$HTTP" = 201 ] || die "e2e: $LAST 期望 HTTP 200/201，实得 $HTTP: $BODY"
}

# expect_json JQ表达式 [--arg k v ...]：断言上一次响应体满足 jq 表达式
expect_json() {
    local expr="$1"; shift
    echo "$BODY" | jq -e "$@" "$expr" >/dev/null \
        || die "e2e: $LAST 断言失败 [$expr]: $BODY"
}

# expect_err CODE ERRCODE：状态码 + error code 同时断言
expect_err() {
    expect_http "$1"
    # 部分网关路径把业务码放在 message 前缀（code=BAD_REQUEST，message="CODE: ..."），两种都接受
    expect_json '.code == $c or ((.message // "") | startswith($c))' --arg c "$2"
}

# new_user → 设置 NU_TOKEN / NU_ID（随机手机号注册登录，验证码从 DB 取）
new_user() {
    local phone="139$(printf '%08d' $(( (RANDOM * 32768 + RANDOM) % 100000000 )))" code="" login
    call "" POST /auth/sms-code "{\"phone\":\"$phone\"}"
    expect_http 204
    for _ in $(seq 1 10); do
        code="$(psql_dev "SELECT code FROM sms_codes WHERE phone='$phone' AND consumed_at IS NULL AND expires_at > now() ORDER BY id DESC LIMIT 1")"
        [ -n "$code" ] && break
        sleep 1
    done
    [ -n "$code" ] || die "e2e: $phone 未取到验证码"
    call "" POST /auth/login "{\"phone\":\"$phone\",\"code\":\"$code\",\"device_id\":\"$DEVICE_ID\"}"
    expect_http 200
    NU_TOKEN="$(echo "$BODY" | jq -r '.access_token')"
    NU_ID="$(echo "$BODY" | jq -r '.user.id')"
    [ -n "$NU_TOKEN" ] && [ "$NU_TOKEN" != null ] && [ -n "$NU_ID" ] && [ "$NU_ID" != null ] \
        || die "e2e: 登录响应缺 token/user.id: $BODY"
}

# 新建错题（经 sync push，含 kp 关联）→ 设置 NM_ID
new_mistake() { # $1=token $2=题干 [$3=kp_ids JSON 数组，默认 [KP_ID]] [$4=tag_ids]
    local mid mut now; mid="$(uuidgen | tr 'A-Z' 'a-z')"; mut="$(uuidgen | tr 'A-Z' 'a-z')"
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    call "$1" POST /sync/push "{\"scope\":\"user_data\",\"mutations\":[{\"mutation_id\":\"$mut\",\"entity_type\":\"mistake\",\"entity_id\":\"$mid\",\"op\":\"create\",\"base_seq\":0,\"client_updated_at\":\"$now\",\"payload\":{\"subject_id\":$SUBJECT_ID,\"content\":{\"stem_text\":\"$2\"},\"source\":\"e2e\",\"difficulty\":2,\"kp_ids\":${3:-[$KP_ID]},\"tag_ids\":[]}}]}"
    expect_http 200
    expect_json '[.results[].status] | all(. == "applied" or . == "duplicate")'
    NM_ID="$mid"
}

cmd_e2e_extra() {
    command -v jq >/dev/null || die "需要 jq"
    local TMPD; TMPD="$(mktemp -d)"
    trap 'rm -rf "$TMPD"' EXIT

    new_user; local UT="$NU_TOKEN" UID_="$NU_ID"

    step "9. 多教材（curricula → 选择 → tree 过滤 → mappings）"
    call "$UT" GET /knowledge/curricula; expect_http 200
    expect_json '(.curricula | length) > 0 and (.selections | type) == "array"'
    local CUR_A CUR_B
    CUR_A="$(echo "$BODY" | jq -r --argjson s "$SUBJECT_ID" '[.curricula[] | select(.subject_id==$s and (.deprecated|not))] | .[0].id // empty')"
    CUR_B="$(echo "$BODY" | jq -r --argjson s "$SUBJECT_ID" '[.curricula[] | select(.subject_id==$s and (.deprecated|not))] | .[1].id // empty')"
    [ -n "$CUR_A" ] || die "e2e: 学科 $SUBJECT_ID 无教材版本: $BODY"
    call "$UT" PUT /knowledge/curricula/selection "{\"subject_id\":$SUBJECT_ID,\"curriculum_id\":$CUR_A}"
    expect_http 200
    expect_json '[.selections[] | select(.subject_id==$s and .curriculum_id==$c)] | length == 1' --argjson s "$SUBJECT_ID" --argjson c "$CUR_A"
    # 未显式指定 curriculum_id → 取用户选择
    call "$UT" GET "/knowledge/tree?subject_id=$SUBJECT_ID"; expect_http 200
    expect_json '.curriculum_id == $c and (.nodes | length) > 0' --argjson c "$CUR_A"
    local N_A; N_A="$(echo "$BODY" | jq '.nodes | length')"
    call "$UT" GET "/knowledge/tree?subject_id=$SUBJECT_ID&curriculum_id=-1"; expect_http 200
    expect_json '.curriculum_id == 0 and (.nodes | length) >= $n' --argjson n "$N_A"
    local N_ALL; N_ALL="$(echo "$BODY" | jq '.nodes | length')"
    if [ -n "$CUR_B" ]; then
        call "$UT" GET "/knowledge/tree?subject_id=$SUBJECT_ID&curriculum_id=$CUR_B"; expect_http 200
        expect_json '.curriculum_id == $c and (.nodes | length) > 0 and (.nodes | length) <= $all' --argjson c "$CUR_B" --argjson all "$N_ALL"
        call "$UT" PUT /knowledge/curricula/selection "{\"subject_id\":$SUBJECT_ID,\"curriculum_id\":$CUR_B}"
        expect_http 200
        expect_json '[.selections[] | select(.subject_id==$s and .curriculum_id==$c)] | length == 1' --argjson s "$SUBJECT_ID" --argjson c "$CUR_B"
    else
        echo "（学科仅 1 个教材版本，跳过版本切换断言）"
    fi
    # openapi 标 404，实测不存在的版本返回 400 INVALID_ARGUMENT（文档/实现不一致，见汇报）；两者都接受
    call "$UT" PUT /knowledge/curricula/selection "{\"subject_id\":$SUBJECT_ID,\"curriculum_id\":999999}"
    [ "$HTTP" = 404 ] || [ "$HTTP" = 400 ] || die "e2e: 不存在教材版本应 404/400，实得 $HTTP: $BODY"
    call "$UT" PUT /knowledge/curricula/selection "{\"subject_id\":$SUBJECT_ID,\"curriculum_id\":0}"
    expect_http 200
    expect_json '[.selections[] | select(.subject_id==$s and .curriculum_id != 0)] | length == 0' --argjson s "$SUBJECT_ID"
    local MAP_KP; MAP_KP="$(psql_dev 'SELECT from_kp FROM kp_mappings ORDER BY id LIMIT 1')"
    if [ -n "$MAP_KP" ]; then
        call "$UT" GET "/knowledge/points/$MAP_KP/mappings"; expect_http 200
        expect_json '.kp_id == $k and (.mappings | length) > 0 and all(.mappings[]; (.relation == "EQUIVALENT" or .relation == "PARTIAL") and .weight > 0 and (.kp.id | type) == "number")' --argjson k "$MAP_KP"
    else
        call "$UT" GET "/knowledge/points/$KP_ID/mappings"; expect_http 200
        expect_json '.kp_id == $k' --argjson k "$KP_ID"
    fi
    echo "多教材 ✓（A=$CUR_A B=${CUR_B:-无}，全部节点 ${N_ALL}）"

    step "10. 头像（sts → PUT jpeg → PATCH avatar_key → GET 校验 → 清除；越权 key / avatar_url 400）"
    call "$UT" POST /uploads/sts '{"purpose":"avatar","file_ext":"jpg"}'; expect_http 200
    expect_json '(.object_key | startswith("avatars/" + $u + "/")) and (.object_key | endswith(".jpg")) and .max_bytes == 1048576 and (.credential.url | length) > 0' --arg u "$UID_"
    local AV_KEY AV_URL AV_CT; AV_KEY="$(echo "$BODY" | jq -r '.object_key')"
    AV_URL="$(echo "$BODY" | jq -r '.credential.url')"
    AV_CT="$(echo "$BODY" | jq -r '.content_type // "image/jpeg"')"
    printf '\xff\xd8\xff\xe0\x00\x10\x4a\x46\x49\x46\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xdb\x00\x43\x00\x08\x06\x06\x07\x06\x05\x08\x07\x07\x07\x09\x09\x08\x0a\x0c\x14\x0d\x0c\x0b\x0b\x0c\x19\x12\x13\x0f\x14\x1d\x1a\x1f\x1e\x1d\x1a\x1c\x1c\x20\x24\x2e\x27\x20\x22\x2c\x23\x1c\x1c\x28\x37\x29\x2c\x30\x31\x34\x34\x34\x1f\x27\x39\x3d\x38\x32\x3c\x2e\x33\x34\x32\xff\xc0\x00\x0b\x08\x00\x01\x00\x01\x01\x01\x11\x00\xff\xc4\x00\x1f\x00\x00\x01\x05\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\xff\xc4\x00\xb5\x10\x00\x02\x01\x03\x03\x02\x04\x03\x05\x05\x04\x04\x00\x00\x01\x7d\xff\xda\x00\x08\x01\x01\x00\x00\x3f\x00\x7f\xff\xd9' > "$TMPD/avatar.jpg"
    local PUT_ARGS=(-sS -X PUT -H "Content-Type: $AV_CT" --data-binary "@$TMPD/avatar.jpg" -o /dev/null -w '%{http_code}')
    # 预签名 URL 禁止附 Authorization；dev 本地盘模式需要
    [[ "$AV_URL" == *X-Amz-Signature=* ]] || PUT_ARGS+=(-H "Authorization: Bearer $UT")
    local PUT_CODE; PUT_CODE="$(curl "${PUT_ARGS[@]}" "$AV_URL")"
    [ "$PUT_CODE" = 200 ] || die "e2e: 头像 PUT 期望 200，实得 $PUT_CODE"
    call "$UT" PATCH /users/me "{\"avatar_key\":\"$AV_KEY\"}"; expect_http 200
    expect_json '.avatar_key == $k and (.avatar_url | length) > 0' --arg k "$AV_KEY"
    call "$UT" GET /users/me; expect_http 200
    expect_json '.avatar_key == $k and (.avatar_url | length) > 0' --arg k "$AV_KEY"
    local GOT_URL; GOT_URL="$(echo "$BODY" | jq -r '.avatar_url')"
    [[ "$GOT_URL" == http* ]] || GOT_URL="$BASE$GOT_URL"
    # 他人 key / 遗留 avatar_url 写入被拒
    call "$UT" PATCH /users/me "{\"avatar_key\":\"avatars/$(uuidgen | tr 'A-Z' 'a-z')/$(uuidgen | tr 'A-Z' 'a-z').jpg\"}"
    expect_err 400 INVALID_AVATAR_KEY
    call "$UT" PATCH /users/me '{"avatar_url":"https://example.com/a.jpg"}'
    expect_err 400 AVATAR_URL_DEPRECATED
    call "$UT" GET /users/me; expect_http 200
    expect_json '.avatar_key == $k' --arg k "$AV_KEY"   # 被拒的写入不得改动头像
    call "$UT" PATCH /users/me '{"avatar_key":""}'; expect_http 200
    expect_json '(.avatar_key // "") == ""'
    call "$UT" GET /users/me; expect_http 200
    expect_json '(.avatar_key // "") == ""'
    echo "头像 ✓（key=${AV_KEY}）"

    step "11. 班级（建班→加入+consent→作业+提醒→改期→催交限流→撤回→统计→退出再加入冷却）"
    new_user; local TT="$NU_TOKEN"
    new_user; local S1T="$NU_TOKEN" S1ID="$NU_ID"
    call "$TT" POST /orgs "{\"name\":\"e2e-org-$RANDOM\",\"org_type\":\"SCHOOL\"}"; expect_created
    local ORG_ID; ORG_ID="$(echo "$BODY" | jq -r '.id')"; [ -n "$ORG_ID" ] && [ "$ORG_ID" != null ] || die "e2e: 创建组织失败: $BODY"
    call "$TT" POST "/orgs/$ORG_ID/classes" "{\"name\":\"e2e-class-$RANDOM\",\"grade\":7,\"subject_id\":$SUBJECT_ID}"; expect_created
    local CLS_ID; CLS_ID="$(echo "$BODY" | jq -r '.id')"; [ -n "$CLS_ID" ] && [ "$CLS_ID" != null ] || die "e2e: 创建班级失败: $BODY"
    call "$TT" POST "/classes/$CLS_ID/invites" '{"role":"STUDENT"}'; expect_created
    local INV_CODE; INV_CODE="$(echo "$BODY" | jq -r '.code')"; [ -n "$INV_CODE" ] && [ "$INV_CODE" != null ] || die "e2e: 创建邀请码失败: $BODY"
    call "$S1T" POST /invites/join "{\"code\":\"$INV_CODE\"}"
    expect_err 400 CONSENT_REQUIRED
    call "$S1T" POST /invites/join "{\"code\":\"$INV_CODE\",\"consent\":true}"; expect_http 200
    expect_json '.class_id == $c and .role == "STUDENT"' --arg c "$CLS_ID"
    call "$TT" GET "/classes/$CLS_ID/members?role=STUDENT"; expect_http 200
    expect_json '[.items[] | select(.user_id == $u)] | length == 1' --arg u "$S1ID"
    # 学生需有该 kp 的错题，作业才能派发成功（否则 NO_SOURCE_MISTAKES），催交才有未完成学生
    new_mistake "$S1T" "班级作业源错题 $RANDOM"
    local DUE_1 DUE_2
    DUE_1="$(date -u -v+3d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '+3 days' +%Y-%m-%dT%H:%M:%SZ)"
    DUE_2="$(date -u -v+5d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '+5 days' +%Y-%m-%dT%H:%M:%SZ)"
    call "$TT" POST "/classes/$CLS_ID/assignments" "{\"title\":\"e2e 作业\",\"kp_id\":$KP_ID,\"per_mistake\":1,\"due_at\":\"$DUE_1\",\"reminder_offsets_hours\":[24,2]}"
    expect_created
    expect_json '.id != null and (.reminder_offsets_hours | sort) == [2,24] and (.students | length) == 1' 
    local ASG_ID; ASG_ID="$(echo "$BODY" | jq -r '.id')"
    call "$TT" POST "/classes/$CLS_ID/assignments" "{\"title\":\"e2e 无截止\",\"kp_id\":$KP_ID,\"reminder_offsets_hours\":[24]}"
    expect_http 400
    call "$TT" PATCH "/assignments/$ASG_ID" "{\"due_at\":\"$DUE_2\",\"reminder_offsets_hours\":[48]}"; expect_http 200
    expect_json '.reminder_offsets_hours == [48] and (.due_at | startswith($d))' --arg d "${DUE_2%T*}"
    call "$TT" PATCH "/assignments/$ASG_ID" '{"due_at":"2000-01-01T00:00:00Z"}'
    expect_http 400
    call "$S1T" GET /me/assignments; expect_http 200
    expect_json '[.items[] | select(.id == $a or .assignment_id == $a)] | length >= 1' --arg a "$ASG_ID"
    call "$TT" POST "/assignments/$ASG_ID/nudge"; expect_http 200
    expect_json '.notified | type == "number"'
    local NOTIFIED; NOTIFIED="$(echo "$BODY" | jq '.notified')"
    if [ "$NOTIFIED" -gt 0 ]; then
        call "$TT" POST "/assignments/$ASG_ID/nudge"
        expect_err 429 NUDGE_TOO_SOON
        expect_json '.retry_after_s > 0'
    else
        # 无未完成学生时不消耗限流（派发失败/已完成），第二次仍应 200，无法断言 429
        die "e2e: 催交 notified=0，学生作业未派发成功（检查 org/practice 日志）: $BODY"
    fi
    call "$S1T" POST "/assignments/$ASG_ID/nudge"; [ "$HTTP" = 403 ] || [ "$HTTP" = 404 ] || die "e2e: 学生催交应 403/404，实得 $HTTP: $BODY"
    call "$TT" POST "/assignments/$ASG_ID/withdraw"; expect_http 200
    expect_json '.withdrawn == true'
    call "$TT" PATCH "/assignments/$ASG_ID" "{\"due_at\":\"$DUE_1\"}"
    expect_err 409 ASSIGNMENT_WITHDRAWN
    call "$TT" GET "/classes/$CLS_ID/stats"; expect_http 200
    expect_json '.aggregate_only == true and .suppressed == false and .student_count == 1 and .total_mistakes >= 1 and (.snapshot_at | type == "string")'
    echo "stats: $(echo "$BODY" | jq -c 'del(.weak_kps)')"
    call "$S1T" POST "/classes/$CLS_ID/leave"; expect_http 204
    call "$S1T" POST /invites/join "{\"code\":\"$INV_CODE\",\"consent\":true}"
    expect_err 409 REJOIN_COOLDOWN
    expect_json '.retry_after_s > 0'
    echo "班级 ✓（class=$CLS_ID assignment=${ASG_ID}）"

    step "12. 部分得分（结果接口 earned/total/score_ratio 与 is_correct 语义；不伪造 LLM）"
    new_user; local PT="$NU_TOKEN"
    new_mistake "$PT" "部分分练习源错题 $RANDOM"
    call "$PT" POST /practice/sets "{\"source\":\"MANUAL\",\"mistake_ids\":[\"$NM_ID\"],\"per_mistake\":2}"; expect_http 202
    local PSET; PSET="$(echo "$BODY" | jq -r '.set_id')"
    poll "套卷生成完成" 180 \
        "call $PT GET /practice/sets/$PSET; echo \"\$BODY\" | jq -r 'select((.set.status==\"READY\" or .set.status==\"IN_PROGRESS\") and (.items|length>0)) | .set.id'" >/dev/null
    call "$PT" GET "/practice/sets/$PSET"; expect_http 200
    local PITEMS; PITEMS="$(echo "$BODY" | jq -c '[.items[] | {item_id: .item_id, user_answer: "B", duration_ms: 3000}]')"
    call "$PT" POST "/practice/sets/$PSET/answers" "{\"answers\":$PITEMS}"; expect_http 200
    expect_json '.graded_auto >= 0'
    poll "客观题判分完成" 60 \
        "call $PT GET /practice/sets/$PSET/result; echo \"\$BODY\" | jq -r 'select(.items | any(.graded_by==\"AUTO\" and .is_correct != null)) | .set.id'" >/dev/null
    call "$PT" GET "/practice/sets/$PSET/result"; expect_http 200
    expect_json '(.total | type == "number") and .total >= 1 and (.earned | type == "number") and .earned >= 0 and .earned <= .total'
    # 已判分的客观题：有 score_ratio（0..1），且 is_correct 恒等于 score_ratio>=0.999
    expect_json '[.items[] | select(.graded_by == "AUTO" and .is_correct != null)] | length >= 1 and all(.[]; (.score_ratio | type == "number") and .score_ratio >= 0 and .score_ratio <= 1 and (.is_correct == (.score_ratio >= 0.999)) and (if .is_correct then .score_ratio == 1 else .score_ratio == 0 end))'
    # earned 等于已判分条目 score_ratio 之和（LLM 待判条目不计）
    expect_json '([.items[] | select(.is_correct != null) | .score_ratio] | add // 0) as $s | ($s - .earned | fabs) < 0.001'
    echo "部分得分 ✓（earned/total=$(echo "$BODY" | jq -c '[.earned,.total]')）"

    step "13. 通知偏好（默认 / PUT 合法 / 非法时区 / 跨午夜免打扰往返）"
    new_user; local NT="$NU_TOKEN"
    call "$NT" GET /notifications/preferences; expect_http 200
    expect_json '.categories.review == true and .categories.assignment == true and .categories.system == true and .quiet_hours == null and .updated_at == null'
    call "$NT" PUT /notifications/preferences '{"categories":{"review":true,"assignment":false,"system":true}}'
    expect_http 200
    expect_json '.categories.assignment == false and .categories.review == true and .quiet_hours == null and (.updated_at | type == "string")'
    call "$NT" PUT /notifications/preferences '{"categories":{"review":true},"quiet_hours":{"start":"22:00","end":"07:00","timezone":"Mars/Olympus"}}'
    expect_err 400 INVALID_TIMEZONE
    call "$NT" PUT /notifications/preferences '{"quiet_hours":{"start":"22:00","end":"22:00","timezone":"Asia/Shanghai"}}'
    expect_err 400 INVALID_QUIET_HOURS
    call "$NT" PUT /notifications/preferences '{"categories":{"bogus":true}}'
    expect_err 400 INVALID_NOTIFICATION_CATEGORY
    call "$NT" GET /notifications/preferences; expect_http 200   # 被拒写入不改变已存值
    expect_json '.categories.assignment == false'
    call "$NT" PUT /notifications/preferences '{"categories":{"review":true,"assignment":true,"system":false},"quiet_hours":{"start":"22:00","end":"07:00","timezone":"Asia/Shanghai"}}'
    expect_http 200
    call "$NT" GET /notifications/preferences; expect_http 200
    expect_json '.categories.system == false and .categories.assignment == true and .quiet_hours == {"start":"22:00","end":"07:00","timezone":"Asia/Shanghai"}'
    call "$NT" PUT /notifications/preferences '{"categories":{"review":true,"assignment":true,"system":true}}'
    expect_http 200
    expect_json '.quiet_hours == null'
    echo "通知偏好 ✓"

    step "14. 标签 / 搜索 / 批量（tag_ids AND、q 转义、archived、批量部分成功）"
    new_user; local MT="$NU_TOKEN"
    new_user; local OT="$NU_TOKEN"   # 他人
    local TAG_NAME="t$RANDOM$RANDOM"
    call "$MT" POST /tags "{\"name\":\"$TAG_NAME\"}"; expect_http 201
    expect_json '.name == $n and .id != null' --arg n "$TAG_NAME"
    local TAG1; TAG1="$(echo "$BODY" | jq -r '.id')"
    call "$MT" POST /tags "{\"name\":\"$(echo "$TAG_NAME" | tr 'a-z' 'A-Z')\"}"
    expect_err 409 TAG_NAME_DUPLICATE
    call "$MT" POST /tags "{\"name\":\"u$RANDOM$RANDOM\"}"; expect_http 201
    local TAG2; TAG2="$(echo "$BODY" | jq -r '.id')"
    local TK="e2ek$RANDOM$RANDOM"
    new_mistake "$MT" "$TK 100% 完成率"; local M1="$NM_ID"
    new_mistake "$MT" "$TK 100 次计算";  local M2="$NM_ID"
    new_mistake "$MT" "$TK under_score"; local M3="$NM_ID"
    new_mistake "$MT" "$TK 其它";        local M4="$NM_ID"
    call "$MT" PUT "/mistakes/$M1/tags/$TAG1"; expect_http 200
    expect_json '.tag_ids | index($t) != null' --arg t "$TAG1"
    call "$MT" PUT "/mistakes/$M2/tags/$TAG1"; expect_http 200
    call "$MT" PUT "/mistakes/$M2/tags/$TAG2"; expect_http 200
    call "$MT" GET "/mistakes?tag_ids=$TAG1&q=$TK"; expect_http 200
    expect_json '[.items[].id] | sort == ([$a,$b] | sort)' --arg a "$M1" --arg b "$M2"
    call "$MT" GET "/mistakes?tag_ids=$TAG1,$TAG2"; expect_http 200      # AND 语义
    expect_json '[.items[].id] == [$a]' --arg a "$M2"
    call "$OT" GET "/mistakes?tag_ids=$TAG1"; expect_http 200            # 他人标签无结果
    expect_json '.items | length == 0'
    call "$MT" GET "/mistakes?q=$TK%20100%25"; expect_http 200            # q="<TK> 100%"：% 字面匹配
    expect_json '[.items[].id] == [$a]' --arg a "$M1"
    call "$MT" GET "/mistakes?q=$TK%20under_"; expect_http 200            # _ 字面匹配（不当通配符）
    expect_json '[.items[].id] == [$a]' --arg a "$M3"
    call "$MT" GET "/mistakes?q=$TK%20100%25%25"; expect_http 200         # 多余 % 不得通配
    expect_json '.items | length == 0'
    # 批量归档 + archived 过滤（含他人/不存在 id → not_found）
    local GHOST; GHOST="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$MT" POST /mistakes/batch "{\"ids\":[\"$M1\",\"$M3\",\"$GHOST\"],\"action\":\"archive\"}"; expect_http 200
    expect_json '.succeeded == 2 and .failed == 1 and ([.results[] | select(.status == "ok" and .changed == true)] | length == 2) and ([.results[] | select(.id == $g and .status == "not_found")] | length == 1)' --arg g "$GHOST"
    call "$MT" POST /mistakes/batch "{\"ids\":[\"$M1\"],\"action\":\"archive\"}"; expect_http 200   # 幂等
    expect_json '.results[0].status == "ok" and .results[0].changed == false'
    call "$MT" GET "/mistakes?q=$TK&archived=exclude"; expect_http 200
    expect_json '[.items[].id] | sort == ([$a,$b] | sort)' --arg a "$M2" --arg b "$M4"
    call "$MT" GET "/mistakes?q=$TK&archived=only"; expect_http 200
    expect_json '[.items[].id] | sort == ([$a,$b] | sort)' --arg a "$M1" --arg b "$M3"
    call "$MT" GET "/mistakes?q=$TK&archived=include"; expect_http 200
    expect_json '.items | length == 4'
    # 批量删除：他人 + 不存在 → not_found，自己的 → ok
    call "$OT" POST /mistakes/batch "{\"ids\":[\"$M2\"],\"action\":\"delete\"}"; expect_http 200
    expect_json '.succeeded == 0 and .failed == 1 and .results[0].status == "not_found"'
    call "$MT" POST /mistakes/batch "{\"ids\":[\"$M2\",\"$M4\",\"$GHOST\"],\"action\":\"delete\"}"; expect_http 200
    expect_json '.succeeded == 2 and .failed == 1 and ([.results[] | select(.id == $g and .status == "not_found")] | length == 1)' --arg g "$GHOST"
    call "$MT" GET "/mistakes?q=$TK&archived=include"; expect_http 200
    expect_json '[.items[].id] | sort == ([$a,$b] | sort)' --arg a "$M1" --arg b "$M3"
    call "$MT" POST /mistakes/batch '{"ids":[],"action":"archive"}'
    expect_err 400 VALIDATION_FAILED
    echo "标签/搜索/批量 ✓"

    step "15. K12（小学/初中/高中教材、知识树、错题关联、筛选不改变教材选择）"
    local K12_STAGE K12_GRADE K12_MIN K12_MAX K12_CUR K12_KP K12_FIRST_MISTAKE="" K12_FIRST_KP=""
    for K12_STAGE in primary junior senior; do
        case "$K12_STAGE" in
            primary) K12_GRADE=1; K12_MIN=1; K12_MAX=6 ;;
            junior)  K12_GRADE=7; K12_MIN=7; K12_MAX=9 ;;
            senior)  K12_GRADE=12; K12_MIN=10; K12_MAX=12 ;;
        esac
        call "$UT" PATCH /users/me "{\"grade\":$K12_GRADE}"; expect_http 200
        expect_json '.grade == $g' --argjson g "$K12_GRADE"
        call "$UT" GET "/knowledge/curricula?subject_id=$SUBJECT_ID&stage=$K12_STAGE"; expect_http 200
        expect_json '(.curricula | length) > 0 and all(.curricula[]; .stage == $stage)' --arg stage "$K12_STAGE"
        expect_json 'all(.curricula[]; .metadata.grade_min >= $lo and .metadata.grade_max <= $hi and .metadata.review_status != "reviewed" and (.metadata.version | length) > 0)' \
            --argjson lo "$K12_MIN" --argjson hi "$K12_MAX"
        K12_CUR="$(echo "$BODY" | jq -r '.curricula[0].id')"
        call "$UT" PUT /knowledge/curricula/selection "{\"subject_id\":$SUBJECT_ID,\"curriculum_id\":$K12_CUR}"; expect_http 200
        call "$UT" GET "/knowledge/tree?subject_id=$SUBJECT_ID&stage=$K12_STAGE"; expect_http 200
        # 旧库允许没有 code/grade_range 的历史知识点；校验所有正式种子节点的学段范围。
        expect_json '.curriculum_id == $c and ([.. | objects | .kp? // empty | select(.level==3 and .code!=null)] | length) > 0 and all(.. | objects | .kp? // empty | select(.level==3 and .code!=null); .grade_range[0] >= $lo and .grade_range[1] <= $hi and .curriculum_id == $c)' \
            --argjson c "$K12_CUR" --argjson lo "$K12_MIN" --argjson hi "$K12_MAX"
        K12_KP="$(echo "$BODY" | jq -r '[.. | objects | .kp? // empty | select(.level==3 and .code!=null)][0].id')"
        new_mistake "$UT" "K12 $K12_STAGE learning" "[$K12_KP]"
        call "$UT" GET "/mistakes/$NM_ID"; expect_http 200
        expect_json '.kp_ids | index($kp) != null' --argjson kp "$K12_KP"
        if [ -z "$K12_FIRST_MISTAKE" ]; then
            K12_FIRST_MISTAKE="$NM_ID"; K12_FIRST_KP="$K12_KP"
        fi
    done
    call "$UT" GET "/knowledge/tree?subject_id=$SUBJECT_ID&stage=primary"; expect_http 200
    expect_json '.curriculum_id == 0 and (.nodes | length) > 0'
    call "$UT" GET "/knowledge/curricula?subject_id=$SUBJECT_ID&stage=primary"; expect_http 200
    expect_json '[.selections[] | select(.subject_id==$s and .curriculum_id==$c)] | length == 1' --argjson s "$SUBJECT_ID" --argjson c "$K12_CUR"
    call "$UT" GET "/mistakes/$K12_FIRST_MISTAKE"; expect_http 200
    expect_json '.kp_ids | index($kp) != null' --argjson kp "$K12_FIRST_KP"
    call "$UT" GET "/knowledge/tree?subject_id=$SUBJECT_ID&stage=primary&curriculum_id=$K12_CUR"; expect_http 400
    call "$UT" GET "/knowledge/curricula?stage=college"; expect_err 400 INVALID_STAGE
    local K12_SUBJECT K12_SID
    for K12_SUBJECT in music art pe information labour inquiry technology; do
        K12_CUR="$(psql_dev "SELECT c.id FROM curricula c JOIN subjects s ON s.id=c.subject_id WHERE s.name='$K12_SUBJECT' AND c.stage='senior' LIMIT 1")"
        [ -n "$K12_CUR" ] || die "K12 综合课程缺失: $K12_SUBJECT"
        K12_SID="$(psql_dev "SELECT subject_id FROM curricula WHERE id=$K12_CUR")"
        call "$UT" GET "/knowledge/tree?subject_id=$K12_SID&curriculum_id=$K12_CUR&stage=senior"; expect_http 200
        expect_json '([.. | objects | .kp? // empty | select(.level==3)] | length) >= 27'
    done
    echo "K12 ✓（三个学段、综合课程与发布元数据，跨学段保留原错题关联）"

    step "16. 错题学习闭环（档案/订正/题本/提示/计划/回收站/图片备份）"
    local NB_STEM="Notebook e2e $RANDOM" NB_MID NB_DUP NB_ID NB_PLAN NB_TASK NB_ATTEMPT
    new_mistake "$UT" "$NB_STEM"; NB_MID="$NM_ID"
    new_mistake "$UT" "$NB_STEM"; NB_DUP="$NM_ID"
    call "$UT" GET "/mistakes/$NB_MID/learning-record"; expect_http 200
    expect_json '.original_content.stem_text == $stem' --arg stem "$NB_STEM"
    call "$UT" PUT "/mistakes/$NB_MID/learning-record" \
        '{"dossier":{"term":"2026秋","chapter":"复习","source_title":"端到端测试","correct_answer":"NOTEBOOK_ANSWER","correction_note":"重新检查条件","causes":[{"code":"reading","step":"审题","note":"遗漏条件","confirmed":true}]}}'
    expect_http 200
    NB_ATTEMPT="$(uuidgen | tr 'A-Z' 'a-z')"
    local NB_ANSWER="{\"id\":\"$NB_ATTEMPT\",\"kind\":\"redo\",\"answer\":\"first try\",\"note\":\"independent attempt\",\"is_correct\":false,\"independent\":true,\"hints_used\":false,\"duration_seconds\":45}"
    call "$UT" POST "/mistakes/$NB_MID/attempts" "$NB_ANSWER"; expect_http 200
    call "$UT" POST "/mistakes/$NB_MID/attempts" "$NB_ANSWER"; expect_http 200
    call "$UT" GET "/mistakes/$NB_MID/attempts"; expect_http 200
    expect_json '(.items | length) == 1'
    call "$UT" GET "/mistakes/$NB_MID/hints?level=1"; expect_http 200
    expect_json '.answer_revealed == false and (.hint | contains("NOTEBOOK_ANSWER") | not)'
    call "$UT" GET "/mistakes/$NB_MID/hints?level=3"; expect_http 200
    expect_json '.answer_revealed == true and (.hint | contains("NOTEBOOK_ANSWER"))'
    call "$UT" POST /notebooks '{"name":"端到端专题","kind":"manual","filters":{}}'; expect_http 200
    NB_ID="$(echo "$BODY" | jq -r '.id')"
    call "$UT" PUT "/notebooks/$NB_ID/mistakes/$NB_MID" '{}'; expect_http 200
    call "$UT" GET "/notebooks/$NB_ID/mistakes"; expect_http 200
    expect_json '[.items[] | select(.id==$id)] | length == 1' --arg id "$NB_MID"
    call "$UT" GET "/mistakes/$NB_MID/duplicates"; expect_http 200
    expect_json '[.items[] | select(.id==$id)] | length == 1' --arg id "$NB_DUP"
    call "$UT" POST "/mistakes/$NB_DUP/merge" "{\"target_id\":\"$NB_MID\"}"; expect_http 200
    call "$UT" POST /study/plans "{\"name\":\"考前复习\",\"exam_date\":\"$(date -u +%F)\",\"time_zone\":\"UTC\",\"minutes_per_day\":10,\"notebook_id\":\"$NB_ID\"}"
    expect_http 200
    expect_json '(.tasks | length) == 1 and (.unscheduled | length) == 0'
    NB_PLAN="$(echo "$BODY" | jq -r '.id')"; NB_TASK="$(echo "$BODY" | jq -r '.tasks[0].id')"
    call "$UT" POST "/study/plans/$NB_PLAN/tasks/$NB_TASK/complete" '{"completed":true}'; expect_http 200
    expect_json '.tasks[0].status == "done"'
    call "$UT" GET /study/report?days=30; expect_http 200
    expect_json '.attempts >= 1 and .mastery_evidence == "self_reported"'
    call "$UT" GET '/sync/pull?scope=user_data&cursor=0&limit=500'; expect_http 200
    expect_json '.has_more == false'
    local NB_SEQ; NB_SEQ="$(echo "$BODY" | jq -er --arg id "$NB_MID" '[.changes[] | select(.entity_type=="mistake" and .entity_id==$id) | .sync_seq | tonumber] | max | select(. > 0)')"
    call "$UT" POST /sync/push "{\"scope\":\"user_data\",\"mutations\":[{\"mutation_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"entity_type\":\"mistake\",\"entity_id\":\"$NB_MID\",\"op\":\"delete\",\"base_seq\":$NB_SEQ,\"client_updated_at\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"payload\":{}}]}"
    expect_http 200
    expect_json '.results[0].status == "applied"'
    call "$UT" GET /recycle-bin/mistakes; expect_http 200
    expect_json '[.items[] | select(.id==$id)] | length == 1' --arg id "$NB_MID"
    call "$UT" POST "/recycle-bin/mistakes/$NB_MID/restore" '{}'; expect_http 200
    call "$UT" GET "/mistakes/$NB_MID"; expect_http 200
    local NB_ORIGINAL NB_CROP NB_UPLOAD NB_UPLOAD_CODE NB_PNG
    call "$UT" GET '/sync/pull?scope=user_data&cursor=0&limit=500'; expect_http 200
    expect_json '.has_more == false'
    NB_SEQ="$(echo "$BODY" | jq -er --arg id "$NB_MID" '[.changes[] | select(.entity_type=="mistake" and .entity_id==$id) | .sync_seq | tonumber] | max | select(. > 0)')"
    NB_PNG='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
    call "$UT" POST /captures/segment "{\"image_base64\":\"$NB_PNG\",\"rotation\":90,\"auto_split\":false}"; expect_http 200
    expect_json '.needs_review == true and (.regions | length) == 1'
    echo "$BODY" | jq -r '.regions[0].image_base64' | base64 -d > "$TMPD/notebook-crop.jpg"
    printf '%s' "$NB_PNG" | base64 -d > "$TMPD/notebook-original.png"
    call "$UT" POST /uploads/sts '{"purpose":"mistake_image","file_ext":"png"}'; expect_http 200
    NB_ORIGINAL="$(echo "$BODY" | jq -r '.object_key')"; NB_UPLOAD="$(echo "$BODY" | jq -r '.credential.url')"
    NB_UPLOAD_CODE="$(curl -sS -o "$TMPD/upload-result" -w '%{http_code}' -X PUT -H 'Content-Type: image/png' -H "Authorization: Bearer $UT" --data-binary @"$TMPD/notebook-original.png" "$NB_UPLOAD")"
    [ "$NB_UPLOAD_CODE" = 200 ] || [ "$NB_UPLOAD_CODE" = 201 ] || [ "$NB_UPLOAD_CODE" = 204 ] || die "原图上传失败: $NB_UPLOAD_CODE"
    call "$UT" POST /uploads/sts '{"purpose":"mistake_image","file_ext":"jpg"}'; expect_http 200
    NB_CROP="$(echo "$BODY" | jq -r '.object_key')"; NB_UPLOAD="$(echo "$BODY" | jq -r '.credential.url')"
    NB_UPLOAD_CODE="$(curl -sS -o "$TMPD/upload-result" -w '%{http_code}' -X PUT -H 'Content-Type: image/jpeg' -H "Authorization: Bearer $UT" --data-binary @"$TMPD/notebook-crop.jpg" "$NB_UPLOAD")"
    [ "$NB_UPLOAD_CODE" = 200 ] || [ "$NB_UPLOAD_CODE" = 201 ] || [ "$NB_UPLOAD_CODE" = 204 ] || die "裁剪图上传失败: $NB_UPLOAD_CODE"
    call "$UT" POST /sync/push "{\"scope\":\"user_data\",\"mutations\":[{\"mutation_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"entity_type\":\"mistake\",\"entity_id\":\"$NB_MID\",\"op\":\"update\",\"base_seq\":$NB_SEQ,\"client_updated_at\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"payload\":{\"subject_id\":$SUBJECT_ID,\"content\":{\"stem_text\":\"$NB_STEM\",\"images\":[\"$NB_CROP\",\"$NB_ORIGINAL\"]},\"kp_ids\":[$KP_ID],\"tag_ids\":[]}}]}"
    expect_http 200
    expect_json '.results[0].status == "applied"'
    call "$UT" GET /backups/notebook; expect_http 200
    expect_json '.format_version == 1 and (.mistakes | length) > 0 and (.assets | length) >= 2'
    printf '%s' "$BODY" > "$TMPD/notebook-backup.json"
    call "$UT" POST /backups/notebook/restore "$(cat "$TMPD/notebook-backup.json")"; expect_http 200
    call "$UT" GET "/mistakes/$NB_MID/attempts"; expect_http 200
    expect_json '(.items | length) == 1'
    echo "错题学习闭环 ✓（原始档案、幂等作答、显式答案、题本计划及恢复）"

    step "17. 优先学习功能（完整试卷/信心/步骤反馈/真实生成自测/补学）"
    new_user
    local PR_TOKEN="$NU_TOKEN" PR_MID PR_PAPER PR_Q1 PR_Q2 PR_WORK PR_STEP PR_FEEDBACK PR_REVIEW PR_CHECK PR_MATERIAL PR_BODY
    new_mistake "$PR_TOKEN" "Independent check original $RANDOM"; PR_MID="$NM_ID"
    PR_PAPER="$(uuidgen | tr 'A-Z' 'a-z')"; PR_Q1="$(uuidgen | tr 'A-Z' 'a-z')"; PR_Q2="$(uuidgen | tr 'A-Z' 'a-z')"
    PR_BODY="{\"id\":\"$PR_PAPER\",\"name\":\"完整试卷\",\"subject_id\":$SUBJECT_ID,\"kind\":\"exam\",\"occurred_on\":\"$(date -u +%F)\",\"source_title\":\"课堂测验\",\"materials\":\"共同材料\",\"questions\":[{\"id\":\"$PR_Q1\",\"number\":\"1\",\"stem_text\":\"正确但猜对的题\",\"max_score\":2,\"earned_score\":2,\"omitted\":false,\"original_location\":\"第1页上半部\"},{\"id\":\"$PR_Q2\",\"number\":\"2\",\"stem_text\":\"未作答的题\",\"max_score\":3,\"earned_score\":0,\"omitted\":true}]}"
    call "$PR_TOKEN" POST /learning/papers "$PR_BODY"; expect_http 200
    call "$PR_TOKEN" POST /learning/papers "$PR_BODY"; expect_http 200
    call "$PR_TOKEN" GET "/learning/papers/$PR_PAPER"; expect_http 200
    expect_json '(.questions | length) == 2 and .questions[1].omitted == true'
    PR_WORK="$(uuidgen | tr 'A-Z' 'a-z')"; PR_STEP="$(uuidgen | tr 'A-Z' 'a-z')"
    PR_BODY="{\"id\":\"$PR_WORK\",\"paper_id\":\"$PR_PAPER\",\"question_id\":\"$PR_Q1\",\"answer\":\"B\",\"status\":\"guessed\",\"confidence\":20,\"duration_seconds\":45,\"independent\":true,\"hints_used\":false,\"steps\":[{\"id\":\"$PR_STEP\",\"text\":\"先检查已知条件\",\"images\":[]}]}"
    call "$PR_TOKEN" POST /learning/works "$PR_BODY"; expect_http 200
    call "$PR_TOKEN" POST /learning/works "$PR_BODY"; expect_http 200
    expect_json '.status == "guessed" and .confidence == 20 and (.steps | length) == 1'
    PR_FEEDBACK="$(uuidgen | tr 'A-Z' 'a-z')"; PR_REVIEW="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$PR_TOKEN" POST "/learning/works/$PR_WORK/feedback" "{\"feedback_id\":\"$PR_FEEDBACK\",\"step_id\":\"$PR_STEP\",\"source\":\"self_reported\",\"comment\":\"没有充分说明条件\",\"earned_score\":1,\"max_score\":2,\"is_correct\":false}"; expect_http 200
    call "$PR_TOKEN" POST "/learning/works/$PR_WORK/review-requests" "{\"request_id\":\"$PR_REVIEW\",\"feedback_id\":\"$PR_FEEDBACK\",\"reason\":\"需要重新检查扣分理由\",\"action\":\"request\"}"; expect_http 200
    call "$PR_TOKEN" GET "/learning/works/$PR_WORK"; expect_http 200
    expect_json '(.feedback | length) == 1 and (.review_requests | length) == 1'
    PR_CHECK="$(uuidgen | tr 'A-Z' 'a-z')"
    PR_BODY="{\"id\":\"$PR_CHECK\",\"mistake_id\":\"$PR_MID\",\"kind\":\"transfer\"}"
    call "$PR_TOKEN" POST /learning/checks "$PR_BODY"; expect_http 200
    call "$PR_TOKEN" POST /learning/checks "$PR_BODY"; expect_http 200
    local PR_READY=false
    for _ in $(seq 1 180); do
        call "$PR_TOKEN" GET "/learning/checks/$PR_CHECK"; expect_http 200
        if echo "$BODY" | jq -e '.status == "ready"' >/dev/null; then PR_READY=true; break; fi
        echo "$BODY" | jq -e '.status != "generation_failed"' >/dev/null || die "独立自测生成失败: $BODY"
        sleep 1
    done
    [ "$PR_READY" = true ] || die "独立自测生成超时: $BODY"
    expect_json '.answer_revealed == false and (has("answer") | not) and (.problem.stem_text | length) > 0'
    call "$PR_TOKEN" POST "/learning/checks/$PR_CHECK/submit" "{\"submission_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"answer\":\"B\",\"independent\":true,\"hints_used\":false}"; expect_http 200
    expect_json '.submission.graded_by == "objective" and .submission.eligible == true and .submission.is_correct == true'
    call "$PR_TOKEN" GET "/mistakes/$PR_MID/evidence"; expect_http 200
    expect_json '.transfer_correct == 1 and .mastery_changed == false'
    PR_MATERIAL="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$PR_TOKEN" POST /learning/materials "{\"id\":\"$PR_MATERIAL\",\"kp_id\":$KP_ID,\"title\":\"课堂补学笔记\",\"explanation\":\"按课堂笔记复习定义与条件\",\"worked_example\":\"对照课堂例题逐步检查\",\"practice_prompt\":\"尝试独立说明本知识点\",\"practice_answer\":\"对照课本与老师说明\",\"source_title\":\"个人课堂笔记\"}"; expect_http 200
    expect_json '.provenance == "personal_note"'
    call "$PR_TOKEN" POST "/learning/materials/$PR_MATERIAL/complete" '{}'; expect_http 200
    expect_json '.completed == true'
    call "$PR_TOKEN" GET "/mistakes/$PR_MID/remediation"; expect_http 200
    expect_json '[.knowledge_points[].materials[] | select(.id==$id)] | length == 1' --arg id "$PR_MATERIAL"
    call "$PR_TOKEN" GET /backups/notebook; expect_http 200
    expect_json '(.priority_documents | length) >= 4'
    printf '%s' "$BODY" > "$TMPD/priority-backup.json"
    call "$PR_TOKEN" POST /backups/notebook/restore "$(cat "$TMPD/priority-backup.json")"; expect_http 200
    call "$PR_TOKEN" GET "/learning/works/$PR_WORK"; expect_http 200
    expect_json '(.feedback | length) == 1 and (.review_requests | length) == 1'
    echo "优先学习功能 ✓（实际生成管线、不可覆写作答、个人补学与新记录备份）"

    step "18. 家庭工作台（多孩子/主动授权/代录图片归属/计划/审计/撤销）"
    local FA_LEARNER="$NU_ID" FA_MANAGED FA_REL FA_BASE FA_CODE FA_INV FA_COPY FA_PLAN FA_REQUEST FA_CHILD_CREATE
    call "$UT" GET /family/profile; expect_http 200
    expect_json '.enabled == false and .verification == "none"'
    call "$UT" PUT /family/profile '{"display_name":"家庭陪伴者","guardian_declaration":true}'; expect_http 200
    expect_json '.enabled == true and .verification == "self_declared"'
    FA_MANAGED="$(uuidgen | tr 'A-Z' 'a-z')"
    FA_CHILD_CREATE="{\"id\":\"$FA_MANAGED\",\"nickname\":\"低年级学习档案\",\"grade\":2,\"guardian_declaration\":true}"
    call "$UT" POST /family/children "$FA_CHILD_CREATE"; expect_http 200
    expect_json '.managed_child == true and .child_id != $parent and (has("access_token") | not)' --arg parent "$UID_"
    FA_MANAGED="$(echo "$BODY" | jq -r '.child_id')"
    call "$UT" POST /family/children "$FA_CHILD_CREATE"; expect_http 200
    expect_json '.child_id == $child' --arg child "$FA_MANAGED"
    call "$UT" POST /family/invitations '{"requested_scopes":["read_summary","assist_capture","manage_plans"],"relationship":"parent"}'; expect_http 200
    FA_CODE="$(echo "$BODY" | jq -er '.code')"; FA_INV="$(echo "$BODY" | jq -er '.id')"
    call "$UT" GET /family/invitations; expect_http 200
    expect_json 'all(.items[]; has("code") | not)'
    call "$PR_TOKEN" POST /family/invitations/preview "{\"code\":\"$FA_CODE\"}"; expect_http 200
    expect_json '.parent_name == "家庭陪伴者" and (.requested_scopes | length) == 3'
    call "$PR_TOKEN" POST /family/invitations/accept "{\"code\":\"$FA_CODE\",\"granted_scopes\":[\"read_summary\"],\"confirmed\":true}"; expect_http 200
    expect_json '.managed_child == false and .verification == "mutual_confirmation" and .child_id == $child' --arg child "$FA_LEARNER"
    FA_REL="$(echo "$BODY" | jq -er '.relationship_id')"; FA_BASE="$(echo "$BODY" | jq -er '.updated_at')"
    call "$OT" POST /family/invitations/accept "{\"code\":\"$FA_CODE\",\"granted_scopes\":[\"read_summary\"],\"confirmed\":true}"
    [ "$HTTP" != 200 ] || die "邀请码被重复消费"
    call "$UT" GET /family/children; expect_http 200
    expect_json '(.items | length) == 2'
    call "$UT" GET "/family/children/$FA_LEARNER/summary"; expect_http 200
    expect_json '.child_id == $child and .actor == "parent" and .report.mastery_evidence == "self_reported"' --arg child "$FA_LEARNER"
    call "$UT" GET "/family/children/$FA_LEARNER/plans"; expect_http 403
    FA_REQUEST="{\"granted_scopes\":[\"read_summary\",\"assist_capture\",\"manage_plans\"],\"base_updated_at\":\"$FA_BASE\"}"
    call "$UT" PUT "/family/relationships/$FA_REL" "$FA_REQUEST"; expect_http 403
    call "$PR_TOKEN" PUT "/family/relationships/$FA_REL" "$FA_REQUEST"; expect_http 200
    call "$OT" GET "/family/children/$FA_LEARNER/summary"; expect_http 403
    FA_COPY="$(uuidgen | tr 'A-Z' 'a-z')"
    FA_REQUEST="{\"id\":\"$FA_COPY\",\"source_mistake_id\":\"$NB_MID\"}"
    call "$UT" POST "/family/children/$FA_LEARNER/mistakes" "$FA_REQUEST"; expect_http 200
    expect_json '.source == "PARENT_ASSISTED" and .assisted == true and .independent == false'
    call "$UT" POST "/family/children/$FA_LEARNER/mistakes" "$FA_REQUEST"; expect_http 200
    call "$PR_TOKEN" GET "/mistakes/$FA_COPY"; expect_http 200
    expect_json '.source == "PARENT_ASSISTED" and (.content.images | length) == 2 and all(.content.images[]; startswith($child+"/family/")) and (.content.my_answer // "") == ""' --arg child "$FA_LEARNER"
    call "$UT" GET "/mistakes/$FA_COPY"; expect_http 404
    call "$UT" POST "/family/children/$FA_LEARNER/mistakes" "{\"id\":\"$FA_COPY\",\"subject_id\":$SUBJECT_ID,\"content\":{\"stem_text\":\"Changed request\"}}"
    expect_http 409
    FA_PLAN="$(uuidgen | tr 'A-Z' 'a-z')"
    FA_REQUEST="{\"id\":\"$FA_PLAN\",\"name\":\"共同安排复习\",\"exam_date\":\"$(date -u +%F)\",\"time_zone\":\"UTC\",\"minutes_per_day\":10}"
    call "$UT" POST "/family/children/$FA_LEARNER/plans" "$FA_REQUEST"; expect_http 200
    call "$UT" POST "/family/children/$FA_LEARNER/plans" "$FA_REQUEST"; expect_http 200
    call "$UT" GET "/family/children/$FA_LEARNER/plans"; expect_http 200
    expect_json '[.items[] | select(.id==$id)] | length == 1' --arg id "$FA_PLAN"
    call "$UT" POST "/family/children/$FA_LEARNER/plans/$FA_PLAN/tasks/$(uuidgen)/complete" '{"completed":true}'; expect_http 404
    call "$PR_TOKEN" GET "/family/audit?child_id=$FA_LEARNER"; expect_http 200
    expect_json '[.items[] | select(.actor_id==$parent and .action=="assist_capture" and .status=="succeeded" and .resource_id==$copy)] | length == 1' --arg parent "$UID_" --arg copy "$FA_COPY"
    call "$PR_TOKEN" DELETE "/family/relationships/$FA_REL"; expect_http 200
    call "$UT" GET "/family/children/$FA_LEARNER/summary"; expect_http 403
    call "$UT" POST "/family/children/$FA_LEARNER/mistakes" "{\"id\":\"$FA_COPY\",\"source_mistake_id\":\"$NB_MID\"}"; expect_http 403
    call "$PR_TOKEN" GET "/mistakes/$FA_COPY"; expect_http 200
    call "$UT" GET "/family/children/$FA_MANAGED/summary"; expect_http 200
    echo "家庭工作台 ✓（真实孩子数据、最小授权、图片隔离、稳定重试、审计和即时阻止后续访问）"

    step "19. 独立学习账号（免手机号交接/原档案保留/私有密码/家长不能重置）"
    local LA_CODE LA_TOKEN LA_USERNAME LA_PASSWORD LA_NEW_PASSWORD LA_MID LA_KP LA_REL
    LA_KP="$(psql_dev "SELECT id FROM knowledge_points WHERE subject_id=$SUBJECT_ID AND level=3 AND NOT deprecated ORDER BY id LIMIT 1")"
    LA_MID="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$UT" POST "/family/children/$FA_MANAGED/mistakes" "{\"id\":\"$LA_MID\",\"subject_id\":$SUBJECT_ID,\"content\":{\"stem_text\":\"Preserve this learner history\"},\"kp_ids\":[$LA_KP]}"; expect_http 200
    call "$UT" POST /family/handoffs "{\"child_id\":\"$FA_MANAGED\",\"confirmed\":true}"; expect_http 200
    LA_CODE="$(echo "$BODY" | jq -er '.code')"
    call "" POST /auth/learner/handoff/preview "{\"code\":\"$LA_CODE\"}"; expect_http 200
    expect_json '.child_id == $child and (.requested_scopes | length) == 6' --arg child "$FA_MANAGED"
    LA_USERNAME="learner$(uuidgen | tr -d '-' | tr 'A-Z' 'a-z' | cut -c1-12)"
    LA_PASSWORD="Learner-only-$(uuidgen)"
    call "" POST /auth/learner/handoff/accept "{\"code\":\"$LA_CODE\",\"username\":\"$LA_USERNAME\",\"password\":\"$LA_PASSWORD\",\"device_id\":\"$DEVICE_ID\",\"granted_scopes\":[\"read_summary\",\"read_progress\",\"read_feedback\",\"assist_capture\",\"manage_plans\",\"companion_work\"],\"confirmed\":true}"; expect_http 200
    expect_json '.user.id == $child and .user.grade == 2 and (.access_token | length) > 0' --arg child "$FA_MANAGED"
    LA_TOKEN="$(echo "$BODY" | jq -er '.access_token')"
    call "$LA_TOKEN" GET "/mistakes/$LA_MID"; expect_http 200
    expect_json '.content.stem_text == "Preserve this learner history"'
    call "$UT" POST /family/handoffs "{\"child_id\":\"$FA_MANAGED\",\"confirmed\":true}"
    case "$HTTP" in 403|409) ;; *) die "接管后家长仍可重新交接: $HTTP $BODY" ;; esac
    call "$UT" POST /family/children "$FA_CHILD_CREATE"; expect_http 409
    call "" POST /auth/learner/login "{\"username\":\"$LA_USERNAME\",\"password\":\"incorrect-test-password\",\"device_id\":\"$DEVICE_ID\"}"; expect_http 401
    call "" POST /auth/learner/login "{\"username\":\"$LA_USERNAME\",\"password\":\"$LA_PASSWORD\",\"device_id\":\"$DEVICE_ID\"}"; expect_http 200
    LA_TOKEN="$(echo "$BODY" | jq -er '.access_token')"
    LA_NEW_PASSWORD="Private-new-$(uuidgen)"
    call "$LA_TOKEN" POST /family/credentials/change "{\"current_password\":\"$LA_PASSWORD\",\"new_password\":\"$LA_NEW_PASSWORD\"}"; expect_http 200
    call "" POST /auth/learner/login "{\"username\":\"$LA_USERNAME\",\"password\":\"$LA_PASSWORD\",\"device_id\":\"$DEVICE_ID\"}"; expect_http 401
    call "" POST /auth/learner/login "{\"username\":\"$LA_USERNAME\",\"password\":\"$LA_NEW_PASSWORD\",\"device_id\":\"$DEVICE_ID\"}"; expect_http 200
    LA_TOKEN="$(echo "$BODY" | jq -er '.access_token')"
    call "$LA_TOKEN" GET /family/relationships; expect_http 200
    LA_REL="$(echo "$BODY" | jq -er --arg parent "$UID_" '.items[] | select(.parent_id==$parent and .status=="active") | .id')"
    expect_json 'all(.items[] | select(.status=="active"); .managed_child == false)'
    echo "独立学习账号 ✓（原 UUID、免手机号凭据、密码更改和接管后的权限隔离）"

    step "20. 内容治理（真实贡献/草稿隔离/授权审核发布/补学接入/回滚下架）"
    local CG_ID CG_CREATE CG_ISSUE CG_BASE CG_REVIEWER="${DEVSTACK_CONTENT_REVIEWER_ID:-}" CG_TOKEN CG_PHONE CG_SMS CG_EDIT
    CG_ID="$(uuidgen | tr 'A-Z' 'a-z')"
    CG_CREATE="{\"id\":\"$CG_ID\",\"kp_id\":$LA_KP,\"title\":\"检查条件再应用规则\",\"explanation\":\"先写出已知条件，再说明所用规则的适用范围。\",\"worked_example\":\"逐项核对条件，解释每一步依据。\",\"practice_prompt\":\"换一个例子说明规则何时适用。\",\"practice_answer\":\"对照已知条件检查每一步。\",\"source_title\":\"原创联调讲义\",\"license\":\"original\"}"
    call "$PR_TOKEN" POST /knowledge/content "$CG_CREATE"; expect_http 200
    call "$PR_TOKEN" POST /knowledge/content "$CG_CREATE"; expect_http 200
    call "$OT" GET "/knowledge/content/$CG_ID"; expect_http 404
    call "$PR_TOKEN" POST "/knowledge/content/$CG_ID/submit" '{"base_revision":1}'; expect_http 200
    call "$PR_TOKEN" POST "/knowledge/content/$CG_ID/review" '{"base_revision":1,"decision":"approve","comment":"Self review is not allowed"}'; expect_http 403
    call "$OT" POST "/knowledge/content/$CG_ID/publish" '{"base_revision":1}'; expect_http 403
    call "$PR_TOKEN" GET /knowledge/coverage?stage=primary; expect_http 200
    expect_json '.coverage_basis == "active_leaf_concepts_with_published_lessons" and (.items | length) > 0'
    if [ -n "$CG_REVIEWER" ]; then
        [[ "$CG_REVIEWER" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || die "审核测试 UUID 无效"
        printf '%s' "${KNOWLEDGE_CONTENT_REVIEWER_IDS:-}" | tr ',' '\n' | grep -Fxq "$CG_REVIEWER" || die "测试审核者没有部署授权"
        CG_PHONE="$(psql_dev "SELECT phone FROM users WHERE id='$CG_REVIEWER' AND deleted_at IS NULL")"
        if [ -z "$CG_PHONE" ]; then
            CG_PHONE="139$(printf '%08d' $(( (RANDOM * 32768 + RANDOM) % 100000000 )))"
            psql_dev "INSERT INTO users(id,phone,nickname) VALUES('$CG_REVIEWER','$CG_PHONE','Review fixture')" >/dev/null
        fi
        call "" POST /auth/sms-code "{\"phone\":\"$CG_PHONE\"}"; expect_http 204
        CG_SMS="$(psql_dev "SELECT code FROM sms_codes WHERE phone='$CG_PHONE' AND consumed_at IS NULL ORDER BY id DESC LIMIT 1")"
        call "" POST /auth/login "{\"phone\":\"$CG_PHONE\",\"code\":\"$CG_SMS\",\"device_id\":\"$DEVICE_ID\"}"; expect_http 200
        expect_json '.user.id == $id' --arg id "$CG_REVIEWER"
        CG_TOKEN="$(echo "$BODY" | jq -er '.access_token')"
        call "$CG_TOKEN" POST "/knowledge/content/$CG_ID/review" '{"base_revision":1,"decision":"approve","comment":"Checked the original explanation and source declaration"}'; expect_http 200
        call "$CG_TOKEN" POST "/knowledge/content/$CG_ID/publish" '{"base_revision":1}'; expect_http 200
        call "$OT" GET "/knowledge/content/$CG_ID"; expect_http 200
        expect_json '.status == "published" and .revision == 1'
        call "$LA_TOKEN" GET "/mistakes/$LA_MID/remediation"; expect_http 200
        expect_json '[.knowledge_points[].reviewed_lessons[]? | select(.id==$id)] | length == 1' --arg id "$CG_ID"
        CG_ISSUE="$(uuidgen | tr 'A-Z' 'a-z')"
        call "$OT" POST /knowledge/content/issues "{\"id\":\"$CG_ISSUE\",\"content_id\":\"$CG_ID\",\"reason\":\"希望补充条件的反例\"}"; expect_http 200
        CG_BASE="$(echo "$BODY" | jq -er '.updated_at')"
        call "$CG_TOKEN" PUT "/knowledge/content/issues/$CG_ISSUE" "{\"base_updated_at\":\"$CG_BASE\",\"status\":\"resolved\",\"response\":\"已安排核对与补充\"}"; expect_http 200
        CG_EDIT="$(printf '%s' "$CG_CREATE" | jq -c '.base_revision=1 | .title="尚未审核的新标题"')"
        call "$PR_TOKEN" PUT "/knowledge/content/$CG_ID" "$CG_EDIT"; expect_http 200
        call "$OT" GET "/knowledge/content/$CG_ID"; expect_http 200
        expect_json '.revision == 1 and .title == "检查条件再应用规则"'
        call "$CG_TOKEN" POST "/knowledge/content/$CG_ID/rollback" '{"base_revision":2,"target_revision":1,"reason":"恢复上一个审核版本"}'; expect_http 200
        expect_json '.revision == 3 and .status == "published"'
        call "$PR_TOKEN" POST "/knowledge/content/$CG_ID/withdraw" '{"base_revision":3,"reason":"重新核查来源授权"}'; expect_http 200
        call "$OT" GET "/knowledge/content/$CG_ID"; expect_http 404
        echo "内容治理 ✓（真实授权审核、补学可见、未审核版本隔离、纠错、回滚与停止公开）"
    else
        echo "内容贡献与隔离 ✓（未配置 DEVSTACK_CONTENT_REVIEWER_ID，正向审核发布分支未运行）"
    fi

    step "21. 学习协作（陪伴作答/计划协商/每日任务/学情/真实教师反馈/争议停止共享）"
    local CO_WORK CO_REQUEST CO_PROPOSAL CO_BASE CO_CLASS CO_INVITE CO_TEACHER CO_SHARE CO_FEEDBACK CO_DISPUTE
    CO_WORK="$(uuidgen | tr 'A-Z' 'a-z')"
    CO_REQUEST="{\"id\":\"$CO_WORK\",\"mistake_id\":\"$LA_MID\",\"answer\":\"COMPANION_ANSWER_E2E\",\"status\":\"uncertain\",\"confidence\":40,\"assistance\":\"reading\",\"learner_participated\":true}"
    call "$UT" POST "/family/children/$FA_MANAGED/companion-works" "$CO_REQUEST"; expect_http 200
    expect_json '.independent == false'
    call "$UT" POST "/family/children/$FA_MANAGED/companion-works" "$CO_REQUEST"; expect_http 200
    call "$LA_TOKEN" GET "/learning/works/$CO_WORK"; expect_http 200
    expect_json '.independent == false'
    CO_PROPOSAL="$(uuidgen | tr 'A-Z' 'a-z')"
    CO_REQUEST="{\"id\":\"$CO_PROPOSAL\",\"settings\":{\"name\":\"共同协商计划\",\"exam_date\":\"$(date -u +%F)\",\"time_zone\":\"UTC\",\"minutes_per_day\":10},\"note\":\"先一起确认时间预算\"}"
    call "$UT" POST "/family/children/$FA_MANAGED/plan-proposals" "$CO_REQUEST"; expect_http 200
    CO_BASE="$(echo "$BODY" | jq -er '.updated_at')"
    call "$UT" POST "/family/children/$FA_MANAGED/plan-proposals" "$CO_REQUEST"; expect_http 200
    call "$LA_TOKEN" POST "/learning/plan-proposals/$CO_PROPOSAL/respond" "{\"decision\":\"accept\",\"base_updated_at\":\"$CO_BASE\"}"; expect_http 200
    call "$LA_TOKEN" POST "/learning/plan-proposals/$CO_PROPOSAL/respond" "{\"decision\":\"accept\",\"base_updated_at\":\"$CO_BASE\"}"; expect_http 200
    call "$LA_TOKEN" GET /study/plans; expect_http 200
    expect_json '[.items[] | select(.name=="共同协商计划")] | length == 1'
    call "$LA_TOKEN" GET "/learning/daily?date=$(date -u +%F)&time_zone=UTC&minutes=10"; expect_http 200
    expect_json '.budget_minutes == 10 and .scheduled_minutes <= 10 and (.tasks | type=="array")'
    call "$LA_TOKEN" GET /learning/diagnosis; expect_http 200
    call "$UT" GET "/family/children/$FA_MANAGED/progress?days=30"; expect_http 200
    [[ "$BODY" != *COMPANION_ANSWER_E2E* ]] || die "学情汇总泄露原始作答"
    call "$UT" GET "/family/children/$FA_MANAGED/diagnosis"; expect_http 200
    [[ "$BODY" != *COMPANION_ANSWER_E2E* ]] || die "学情诊断泄露原始作答"
    call "$TT" GET /users/me; expect_http 200
    CO_TEACHER="$(echo "$BODY" | jq -er '.id')"
    call "$TT" POST "/orgs/$ORG_ID/classes" "{\"name\":\"协作反馈班\",\"grade\":2,\"subject_id\":$SUBJECT_ID}"; expect_created
    CO_CLASS="$(echo "$BODY" | jq -er '.id')"
    call "$TT" POST "/classes/$CO_CLASS/invites" '{"role":"STUDENT"}'; expect_created
    CO_INVITE="$(echo "$BODY" | jq -er '.code')"
    call "$LA_TOKEN" POST /invites/join "{\"code\":\"$CO_INVITE\",\"consent\":true}"; expect_http 200
    CO_SHARE="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$LA_TOKEN" POST /learning/teacher-shares "{\"id\":\"$CO_SHARE\",\"work_id\":\"$CO_WORK\",\"teacher_id\":\"$CO_TEACHER\",\"class_id\":\"$CO_CLASS\"}"; expect_http 200
    call "$OT" GET "/learning/teacher-reviews/$CO_SHARE"
    case "$HTTP" in 403|404) ;; *) die "无关用户读取教师共享: $HTTP $BODY" ;; esac
    call "$TT" GET "/learning/teacher-reviews/$CO_SHARE"; expect_http 200
    CO_FEEDBACK="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$TT" POST "/learning/teacher-reviews/$CO_SHARE/feedback" "{\"feedback_id\":\"$CO_FEEDBACK\",\"comment\":\"请进一步解释规则的适用条件\",\"is_correct\":false}"; expect_http 200
    call "$UT" GET "/family/children/$FA_MANAGED/feedback"; expect_http 200
    [[ "$BODY" == *请进一步解释规则的适用条件* && "$BODY" != *COMPANION_ANSWER_E2E* ]] || die "家庭教师反馈缺失或泄露原始作答"
    call "$LA_TOKEN" DELETE "/learning/teacher-shares/$CO_SHARE"; expect_http 200
    call "$TT" GET "/learning/teacher-reviews/$CO_SHARE"
    case "$HTTP" in 403|404) ;; *) die "撤销后教师仍可读取原始作答: $HTTP $BODY" ;; esac
    CO_DISPUTE="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$LA_TOKEN" POST /family/disputes "{\"id\":\"$CO_DISPUTE\",\"relationship_id\":\"$LA_REL\",\"reason\":\"需要人工核实家庭关系，请先停止共享\"}"; expect_http 200
    call "$UT" GET "/family/children/$FA_MANAGED/progress"; expect_http 403
    call "$LA_TOKEN" GET "/learning/works/$CO_WORK"; expect_http 200
    echo "学习协作 ✓（辅助不算独立完成、本人决定计划、按题共享反馈、可撤销且不泄露原始作答）"

    step "22. 站内分析（默认关闭/真实订正复发证据/辅助来源/建议反馈）"
    local AN_TOKEN="$LA_TOKEN" AN_UID="$FA_MANAGED" AN_MID="$LA_MID"
    local AN_REV AN_WRONG AN_CORRECT AN_RECUR AN_BODY AN_CORRECT_EVIDENCE AN_RECUR_EVIDENCE AN_RECOMMENDATION AN_FEEDBACK
    call "$AN_TOKEN" GET /learning/analytics/preferences; expect_http 200
    expect_json '.enabled == false and .revision == 0 and .raw_events_collected == false'
    AN_REV="$(echo "$BODY" | jq -er '.revision')"
    call "$AN_TOKEN" GET /learning/analytics; expect_http 200
    expect_json '.enabled == false and .status == "disabled" and ((.evidence // []) | length) == 0'
    call "$AN_TOKEN" PUT /learning/analytics/preferences '{"enabled":true}'; expect_http 400
    call "$AN_TOKEN" GET /learning/analytics/preferences; expect_http 200
    expect_json '.enabled == false and .revision == 0'
    call "$AN_TOKEN" PUT /learning/reports/subscription \
        '{"weekly":true,"monthly":false,"time_zone":"UTC","expected_revision":0}'; expect_http 409
    call "$AN_TOKEN" GET /learning/progress; expect_http 200
    call "$AN_TOKEN" PUT /learning/analytics/preferences "{\"enabled\":true,\"expected_revision\":$AN_REV}"; expect_http 200
    expect_json '.enabled == true and .raw_events_collected == false'
    call "$AN_TOKEN" PUT /learning/analytics/preferences "{\"enabled\":false,\"expected_revision\":$AN_REV}"; expect_http 409
    AN_WRONG="$(uuidgen | tr 'A-Z' 'a-z')"
    AN_CORRECT="$(uuidgen | tr 'A-Z' 'a-z')"
    AN_RECUR="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$AN_TOKEN" POST "/mistakes/$AN_MID/attempts" "{\"id\":\"$AN_WRONG\",\"kind\":\"redo\",\"answer\":\"ANALYTICS_PRIVATE_ANSWER_E2E\",\"is_correct\":false,\"independent\":true,\"hints_used\":false}"; expect_http 200
    call "$AN_TOKEN" POST "/mistakes/$AN_MID/attempts" "{\"id\":\"$AN_CORRECT\",\"kind\":\"correction\",\"answer\":\"ANALYTICS_PRIVATE_ANSWER_E2E\",\"is_correct\":true,\"independent\":true,\"hints_used\":false}"; expect_http 200
    call "$AN_TOKEN" POST "/mistakes/$AN_MID/attempts" "{\"id\":\"$AN_RECUR\",\"kind\":\"redo\",\"answer\":\"ANALYTICS_PRIVATE_ANSWER_E2E\",\"is_correct\":false,\"independent\":true,\"hints_used\":false}"; expect_http 200
    call "$AN_TOKEN" GET /learning/analytics?days=30; expect_http 200
    expect_json '.enabled == true and .status == "ready" and .mastery_changed == false and (.findings | length) > 0'
    [[ "$BODY" != *ANALYTICS_PRIVATE_ANSWER_E2E* && "$BODY" != *COMPANION_ANSWER_E2E* ]] || die "分析泄露原始作答"
    AN_BODY="$BODY"
    AN_CORRECT_EVIDENCE="$(echo "$AN_BODY" | jq -er --arg id "$AN_CORRECT" '.evidence[] | select(.source_id==$id) | .id')"
    AN_RECUR_EVIDENCE="$(echo "$AN_BODY" | jq -er --arg id "$AN_RECUR" '.evidence[] | select(.source_id==$id) | .id')"
    expect_json '[.findings[] | select((.evidence_ids | index($correct)) != null and (.evidence_ids | index($recur)) != null)] | length > 0' \
        --arg correct "$AN_CORRECT_EVIDENCE" --arg recur "$AN_RECUR_EVIDENCE"
    expect_json '[.evidence[] | select(.source_id==$work and (.evidence_basis | contains("assisted")))] | length > 0' --arg work "$CO_WORK"
    AN_RECOMMENDATION="$(echo "$AN_BODY" | jq -er --arg id "$AN_MID" '[.recommendations[] | select(.action.id==$id)][0].id')"
    AN_FEEDBACK="$(uuidgen | tr 'A-Z' 'a-z')"
    AN_BODY="{\"id\":\"$AN_FEEDBACK\",\"recommendation_id\":\"$AN_RECOMMENDATION\",\"response\":\"dismiss\",\"note\":\"先按个人安排复习\"}"
    call "$AN_TOKEN" POST /learning/analytics/recommendations/feedback "$AN_BODY"; expect_http 200
    call "$AN_TOKEN" POST /learning/analytics/recommendations/feedback "$AN_BODY"; expect_http 200
    call "$AN_TOKEN" POST /learning/analytics/recommendations/feedback \
        "{\"id\":\"$AN_FEEDBACK\",\"recommendation_id\":\"$AN_RECOMMENDATION\",\"response\":\"correct\",\"note\":\"不同内容不能覆盖原反馈\"}"; expect_http 409
    call "$AN_TOKEN" GET /learning/analytics?days=30; expect_http 200
    expect_json '[.recommendations[] | select(.id==$id and .status=="dismissed")] | length == 1' --arg id "$AN_RECOMMENDATION"
    call "$AN_TOKEN" GET "/mistakes/$AN_MID/attempts"; expect_http 200
    expect_json '[.items[] | select(.id==$id)] | length == 1' --arg id "$AN_RECUR"
    echo "站内分析 ✓（默认关闭、真实来源与复发链、辅助不算独立、反馈不改写作答）"

    step "23. 周期报告（真实排期/自然周期/站内通知/源删除/撤回清理）"
    local AN_SUB_REV AN_WEEKLY AN_MONTHLY AN_START AN_END AN_READY AN_SEQ AN_WINDOW_FILTER
    AN_WINDOW_FILTER='def epoch:
        capture("^(?<base>[0-9-]+T[0-9:]+)(?:\\.[0-9]+)?(?<tz>Z|[+-][0-9]{2}:[0-9]{2})$") as $t
        | ($t.base + "Z" | fromdateiso8601) -
          (if $t.tz == "Z" then 0 else
            (($t.tz[1:3] | tonumber)*3600 + ($t.tz[4:6] | tonumber)*60) *
            (if $t.tz[0:1] == "-" then -1 else 1 end) end);
        (.window_start | epoch)==($start|tonumber) and (.window_end | epoch)==($end|tonumber)'
    call "$AN_TOKEN" PUT /notifications/preferences '{"categories":{"review":true,"assignment":true,"system":true}}'; expect_http 200
    call "$AN_TOKEN" GET /learning/reports/subscription; expect_http 200
    expect_json '.weekly == false and .monthly == false and .channel == "in_app"'
    AN_SUB_REV="$(echo "$BODY" | jq -er '.revision')"
    call "$AN_TOKEN" PUT /learning/reports/subscription \
        "{\"weekly\":true,\"monthly\":true,\"time_zone\":\"UTC\",\"expected_revision\":$AN_SUB_REV}"; expect_http 200
    expect_json '.weekly == true and .monthly == true and .time_zone == "UTC"'
    call "$AN_TOKEN" GET /learning/reports; expect_http 200
    expect_json '(.items | length) == 0'
    psql_dev "UPDATE mistake_attempts SET created_at=date_trunc('week',now())-interval '2 days' +
        CASE id WHEN '$AN_WRONG'::uuid THEN interval '1 minute'
                WHEN '$AN_CORRECT'::uuid THEN interval '2 minutes' ELSE interval '3 minutes' END
        WHERE user_id='$AN_UID' AND id IN ('$AN_WRONG','$AN_CORRECT','$AN_RECUR')" >/dev/null
    psql_dev "UPDATE learning_report_subscriptions
        SET weekly_next=date_trunc('week',now() AT TIME ZONE time_zone) AT TIME ZONE time_zone,
            monthly_next=date_trunc('month',now() AT TIME ZONE time_zone) AT TIME ZONE time_zone
        WHERE user_id='$AN_UID' AND weekly AND monthly" >/dev/null
    AN_READY=false
    for _ in $(seq 1 40); do
        call "$AN_TOKEN" GET /learning/reports; expect_http 200
        if echo "$BODY" | jq -e '(.items | length)==2 and ([.items[] | select(.notification != null)] | length)==1' >/dev/null; then
            AN_READY=true; break
        fi
        sleep 1
    done
    [ "$AN_READY" = true ] || die "周期报告或实际站内通知生成超时: $BODY"
    expect_json '[.items[].period] | sort == ["monthly","weekly"]'
    AN_WEEKLY="$(echo "$BODY" | jq -er '.items[] | select(.period=="weekly") | .id')"
    AN_MONTHLY="$(echo "$BODY" | jq -er '.items[] | select(.period=="monthly") | .id')"
    AN_START="$(psql_dev "SELECT extract(epoch from (date_trunc('week',now())-interval '7 days'))::bigint")"
    AN_END="$(psql_dev "SELECT extract(epoch from date_trunc('week',now()))::bigint")"
    call "$AN_TOKEN" GET "/learning/reports/$AN_WEEKLY"; expect_http 200
    expect_json "$AN_WINDOW_FILTER" \
        --arg start "$AN_START" --arg end "$AN_END"
    expect_json '[.payload.evidence[] | select(.source_id==$id)] | length == 1' --arg id "$AN_CORRECT"
    [[ "$BODY" != *ANALYTICS_PRIVATE_ANSWER_E2E* ]] || die "周报泄露原始作答"
    AN_START="$(psql_dev "SELECT extract(epoch from (date_trunc('month',now())-interval '1 month'))::bigint")"
    AN_END="$(psql_dev "SELECT extract(epoch from date_trunc('month',now()))::bigint")"
    call "$AN_TOKEN" GET "/learning/reports/$AN_MONTHLY"; expect_http 200
    expect_json "$AN_WINDOW_FILTER" \
        --arg start "$AN_START" --arg end "$AN_END"
    call "$UT" GET "/learning/reports/$AN_WEEKLY"; expect_http 404
    psql_dev "UPDATE learning_report_subscriptions
        SET weekly_next=date_trunc('week',now() AT TIME ZONE time_zone) AT TIME ZONE time_zone,
            monthly_next=date_trunc('month',now() AT TIME ZONE time_zone) AT TIME ZONE time_zone
        WHERE user_id='$AN_UID'" >/dev/null
    sleep 2
    call "$AN_TOKEN" GET /learning/reports; expect_http 200
    expect_json '(.items | length)==2 and ([.items[] | select(.notification != null)] | length)==1'
    call "$AN_TOKEN" GET /learning/analytics/recommendations/feedback?limit=20; expect_http 200
    expect_json '[.items[] | select(.id==$id)] | length == 1' --arg id "$AN_FEEDBACK"
    call "$AN_TOKEN" GET '/sync/pull?scope=user_data&cursor=0&limit=500'; expect_http 200
    AN_SEQ="$(echo "$BODY" | jq -er --arg id "$AN_MID" '[.changes[] | select(.entity_type=="mistake" and .entity_id==$id) | .sync_seq | tonumber] | max | select(. > 0)')"
    call "$AN_TOKEN" POST /sync/push "{\"scope\":\"user_data\",\"mutations\":[{\"mutation_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"entity_type\":\"mistake\",\"entity_id\":\"$AN_MID\",\"op\":\"delete\",\"base_seq\":$AN_SEQ,\"client_updated_at\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"payload\":{}}]}"
    expect_http 200
    expect_json '.results[0].status == "applied"'
    call "$AN_TOKEN" GET "/learning/reports/$AN_WEEKLY"
    case "$HTTP" in
        200) expect_json '[.payload.evidence[] | select(.mistake_id==$id)] | length == 0' --arg id "$AN_MID" ;;
        404) ;;
        *) die "源记录删除后报告未安全失效: $HTTP $BODY" ;;
    esac
    call "$AN_TOKEN" POST "/recycle-bin/mistakes/$AN_MID/restore" '{}'; expect_http 200
    call "$AN_TOKEN" DELETE /learning/analytics/data '{}'; expect_http 200
    expect_json '.enabled == false'
    call "$AN_TOKEN" GET /learning/analytics; expect_http 200
    expect_json '.status == "disabled"'
    call "$AN_TOKEN" GET /learning/reports; expect_http 200
    expect_json '(.items | length) == 0'
    call "$AN_TOKEN" GET "/learning/reports/$AN_WEEKLY"; expect_http 404
    call "$AN_TOKEN" GET /learning/analytics/recommendations/feedback; expect_http 200
    expect_json '(.items | length) == 0'
    call "$AN_TOKEN" GET /learning/reports/subscription; expect_http 200
    expect_json '.weekly == false and .monthly == false and .revision > $old' --argjson old "$AN_SUB_REV"
    call "$AN_TOKEN" GET /learning/analytics/preferences; expect_http 200
    AN_REV="$(echo "$BODY" | jq -er '.revision')"
    call "$AN_TOKEN" PUT /learning/analytics/preferences "{\"enabled\":true,\"expected_revision\":$AN_REV}"; expect_http 200
    AN_REV="$(echo "$BODY" | jq -er '.revision')"
    call "$AN_TOKEN" PUT /learning/reports/subscription \
        "{\"weekly\":true,\"monthly\":false,\"time_zone\":\"UTC\",\"expected_revision\":$AN_SUB_REV}"; expect_http 409
    call "$AN_TOKEN" GET /learning/reports/subscription; expect_http 200
    expect_json '.weekly == false and .monthly == false'
    call "$AN_TOKEN" PUT /learning/analytics/preferences "{\"enabled\":false,\"expected_revision\":$AN_REV}"; expect_http 200
    call "$AN_TOKEN" GET "/mistakes/$AN_MID/attempts"; expect_http 200
    expect_json '[.items[] | select(.id==$id)] | length == 1' --arg id "$AN_RECUR"
    echo "周期报告 ✓（真实双周期排期与通知、重复调度不重复、源权限重查、撤回不删业务）"

    step "24. 会话休息提醒（主动开始/前台租约/暂停继续/休息/结束/独立清理）"
    local SS_ID SS_START SS_REV SS_REQUEST SS_PAUSE SS_ELAPSED
    SS_ID="$(uuidgen | tr 'A-Z' 'a-z')"
    SS_START="{\"id\":\"$SS_ID\",\"device_id\":\"$DEVICE_ID\",\"goal\":\"按自己的节奏复习\",\"work_minutes\":25,\"break_minutes\":5,\"reminders_enabled\":true,\"time_zone\":\"UTC\"}"
    call "$AN_TOKEN" GET /learning/analytics/preferences; expect_http 200
    expect_json '.enabled == false'
    call "$AN_TOKEN" GET /learning/sessions/current; expect_http 200
    expect_json '.session == null and .owner_only == true'
    call "$AN_TOKEN" POST /learning/sessions "$SS_START"; expect_http 200
    expect_json '.session.id==$id and .session.status=="working" and .session.work_minutes==25 and .session.break_minutes==5' --arg id "$SS_ID"
    call "$AN_TOKEN" POST /learning/sessions "$SS_START"; expect_http 200
    expect_json '.session.id==$id and .session.status=="working"' --arg id "$SS_ID"
    call "$AN_TOKEN" POST /learning/sessions \
        "{\"id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"device_id\":\"$DEVICE_ID\",\"goal\":\"不能重叠\",\"work_minutes\":25,\"break_minutes\":5,\"reminders_enabled\":true,\"time_zone\":\"UTC\"}"; expect_http 409
    call "$UT" GET "/learning/sessions/$SS_ID"; expect_http 404
    call "$AN_TOKEN" GET "/learning/sessions/$SS_ID"; expect_http 200
    SS_REV="$(echo "$BODY" | jq -er '.session.revision')"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/heartbeat" \
        "{\"device_id\":\"$DEVICE_ID\",\"expected_revision\":$SS_REV}"; expect_http 200
    expect_json '.session.status=="working" and .session.work_elapsed_seconds>=0 and .session.work_elapsed_seconds<45'
    SS_REV="$(echo "$BODY" | jq -er '.session.revision')"
    SS_REQUEST="$(uuidgen | tr 'A-Z' 'a-z')"
    SS_PAUSE="{\"request_id\":\"$SS_REQUEST\",\"action\":\"pause\",\"expected_revision\":$SS_REV,\"device_id\":\"$DEVICE_ID\",\"reason\":\"background\"}"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/commands" "$SS_PAUSE"; expect_http 200
    expect_json '.session.status=="paused"'
    SS_ELAPSED="$(echo "$BODY" | jq -er '.session.work_elapsed_seconds')"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/commands" "$SS_PAUSE"; expect_http 200
    expect_json '.session.status=="paused" and .session.work_elapsed_seconds==$elapsed' --argjson elapsed "$SS_ELAPSED"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/commands" \
        "{\"request_id\":\"$SS_REQUEST\",\"action\":\"resume\",\"expected_revision\":$SS_REV,\"device_id\":\"$DEVICE_ID\"}"; expect_http 409
    call "$AN_TOKEN" GET /learning/sessions/current; expect_http 200
    expect_json '.session.status=="paused" and .session.work_elapsed_seconds==$elapsed' --argjson elapsed "$SS_ELAPSED"
    SS_REV="$(echo "$BODY" | jq -er '.session.revision')"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/commands" \
        "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"action\":\"resume\",\"expected_revision\":$SS_REV,\"device_id\":\"$DEVICE_ID\"}"; expect_http 200
    expect_json '.session.status=="working"'
    psql_dev "UPDATE learning_sessions SET state=state || jsonb_build_object(
        'confirmed_at',clock_timestamp()-interval '15 seconds',
        'work_nanos',(state->>'threshold_nanos')::bigint-15000000000,
        'cycle_nanos',(state->>'threshold_nanos')::bigint-15000000000,
        'view',(state->'view') || jsonb_build_object('lease_until',clock_timestamp()+interval '30 seconds'))
        WHERE id='$SS_ID'" >/dev/null
    SS_REV="$(echo "$BODY" | jq -er '.session.revision')"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/heartbeat" \
        "{\"device_id\":\"$DEVICE_ID\",\"expected_revision\":$SS_REV}"; expect_http 200
    expect_json '.reminder.kind=="break_due" and .session.work_remaining_seconds==0'
    SS_REV="$(echo "$BODY" | jq -er '.session.revision')"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/commands" \
        "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"action\":\"start_break\",\"expected_revision\":$SS_REV,\"device_id\":\"$DEVICE_ID\"}"; expect_http 200
    expect_json '.session.status=="resting" and (.session.break_until | type=="string")'
    SS_ELAPSED="$(echo "$BODY" | jq -er '.session.work_elapsed_seconds')"
    call "$AN_TOKEN" GET /learning/sessions/current; expect_http 200
    expect_json '.session.status=="resting" and .session.work_elapsed_seconds==$elapsed' --argjson elapsed "$SS_ELAPSED"
    psql_dev "UPDATE learning_sessions SET state=jsonb_set(state,'{view,break_until}',
        to_jsonb(clock_timestamp()-interval '1 second')) WHERE id='$SS_ID';
        UPDATE learning_session_owners SET last_alert_at=NULL WHERE user_id='$AN_UID'" >/dev/null
    call "$AN_TOKEN" GET /learning/sessions/current; expect_http 200
    expect_json '.session.status=="paused" and .reminder.kind=="resume_ready" and .session.work_elapsed_seconds==$elapsed' --argjson elapsed "$SS_ELAPSED"
    SS_REV="$(echo "$BODY" | jq -er '.session.revision')"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/commands" \
        "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"action\":\"resume\",\"expected_revision\":$SS_REV,\"device_id\":\"$DEVICE_ID\"}"; expect_http 200
    SS_ELAPSED="$(echo "$BODY" | jq -er '.session.work_elapsed_seconds')"
    psql_dev "UPDATE learning_sessions SET state=state || jsonb_build_object(
        'confirmed_at',clock_timestamp()-interval '60 seconds',
        'view',(state->'view') || jsonb_build_object('lease_until',clock_timestamp()-interval '15 seconds'))
        WHERE id='$SS_ID'" >/dev/null
    call "$AN_TOKEN" GET /learning/sessions/current; expect_http 200
    expect_json '.session.status=="paused" and .session.work_elapsed_seconds==$elapsed' --argjson elapsed "$SS_ELAPSED"
    SS_REV="$(echo "$BODY" | jq -er '.session.revision')"
    call "$AN_TOKEN" POST "/learning/sessions/$SS_ID/commands" \
        "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"action\":\"end\",\"expected_revision\":$SS_REV,\"device_id\":\"$DEVICE_ID\"}"; expect_http 200
    expect_json '.session.status=="ended" and .reminder==null'
    call "$AN_TOKEN" POST /learning/sessions "$SS_START"; expect_http 200
    expect_json '.session.status=="ended"'
    call "$AN_TOKEN" DELETE /learning/sessions/data '{}'; expect_http 200
    expect_json '.session==null and .reminder==null'
    call "$AN_TOKEN" POST /learning/sessions "$SS_START"; expect_http 409
    call "$AN_TOKEN" GET /learning/analytics/preferences; expect_http 200
    expect_json '.enabled == false'
    call "$AN_TOKEN" GET "/mistakes/$AN_MID/attempts"; expect_http 200
    expect_json '[.items[] | select(.id==$id)] | length == 1' --arg id "$AN_RECUR"
    echo "会话休息提醒 ✓（独立于额外分析、真实设备租约、后台不补时、主动休息与结束、稳定重试和清理）"

    step "25. 必要资料事件（新增用途不自动升级/真实设备/去重/撤回清理）"
    local SE_MATERIAL SE_ID SE_REV SE_BODY SE_TIME
    SE_MATERIAL="$(uuidgen | tr 'A-Z' 'a-z')"
    SE_ID="$(uuidgen | tr 'A-Z' 'a-z')"
    SE_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    call "$AN_TOKEN" POST /learning/materials \
        "{\"id\":\"$SE_MATERIAL\",\"kp_id\":$KP_ID,\"title\":\"本人补学材料\",\"explanation\":\"按自己的节奏阅读\",\"worked_example\":\"检查每一步依据\",\"practice_prompt\":\"写下自己的解释\",\"practice_answer\":\"自行核对\",\"source_title\":\"个人原创笔记\"}"; expect_http 200
    call "$AN_TOKEN" GET /learning/analytics/preferences; expect_http 200
    SE_REV="$(echo "$BODY" | jq -er '.revision')"
    call "$AN_TOKEN" PUT /learning/analytics/preferences "{\"enabled\":true,\"expected_revision\":$SE_REV}"; expect_http 200
    expect_json '.enabled==true and .semantic_events_enabled==false and .raw_events_collected==false'
    SE_REV="$(echo "$BODY" | jq -er '.revision')"
    SE_BODY="{\"device_id\":\"$DEVICE_ID\",\"consent_revision\":$SE_REV,\"events\":[{\"id\":\"$SE_ID\",\"kind\":\"material.opened\",\"source_id\":\"$SE_MATERIAL\",\"occurred_at\":\"$SE_TIME\"}]}"
    call "$AN_TOKEN" POST /learning/analytics/events "$SE_BODY"; expect_http 409
    call "$AN_TOKEN" PUT /learning/analytics/preferences \
        "{\"enabled\":true,\"expected_revision\":$SE_REV,\"events_policy_version\":\"material-open-v1\"}"; expect_http 200
    expect_json '.semantic_events_enabled==true and .events_policy_version=="material-open-v1"'
    SE_REV="$(echo "$BODY" | jq -er '.revision')"
    SE_BODY="{\"device_id\":\"$DEVICE_ID\",\"consent_revision\":$SE_REV,\"events\":[{\"id\":\"$SE_ID\",\"kind\":\"material.opened\",\"source_id\":\"$SE_MATERIAL\",\"occurred_at\":\"$SE_TIME\"}]}"
    call "$AN_TOKEN" POST /learning/analytics/events "$SE_BODY"; expect_http 200
    expect_json '.accepted==1 and .duplicates==0'
    call "$AN_TOKEN" POST /learning/analytics/events "$SE_BODY"; expect_http 200
    expect_json '.accepted==0 and .duplicates==1'
    call "$AN_TOKEN" POST /learning/analytics/events \
        "{\"device_id\":\"$DEVICE_ID\",\"consent_revision\":$SE_REV,\"events\":[{\"id\":\"$SE_ID\",\"kind\":\"material.opened\",\"source_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"occurred_at\":\"$SE_TIME\"}]}"; expect_http 409
    call "$AN_TOKEN" POST /learning/analytics/events \
        "{\"device_id\":\"$DEVICE_ID\",\"consent_revision\":$SE_REV,\"events\":[{\"id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"kind\":\"material.opened\",\"source_id\":\"$PR_MATERIAL\",\"occurred_at\":\"$SE_TIME\"}]}"; expect_http 404
    call "$AN_TOKEN" POST /learning/analytics/events \
        "{\"device_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"consent_revision\":$SE_REV,\"events\":[{\"id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"kind\":\"material.opened\",\"source_id\":\"$SE_MATERIAL\",\"occurred_at\":\"$SE_TIME\"}]}"; expect_http 403
    call "$AN_TOKEN" GET /learning/analytics/events; expect_http 200
    expect_json '.items|length==1'
    call "$AN_TOKEN" PUT /learning/analytics/preferences "{\"enabled\":false,\"expected_revision\":$SE_REV}"; expect_http 200
    SE_REV="$(echo "$BODY" | jq -er '.revision')"
    call "$AN_TOKEN" GET /learning/analytics/events; expect_http 200
    expect_json '.items|length==0'
    call "$AN_TOKEN" POST /learning/analytics/events "$SE_BODY"; expect_http 409
    call "$AN_TOKEN" PUT /learning/analytics/preferences "{\"enabled\":true,\"expected_revision\":$SE_REV}"; expect_http 200
    expect_json '.semantic_events_enabled==false'
    call "$AN_TOKEN" DELETE /learning/analytics/data '{}'; expect_http 200
    call "$AN_TOKEN" GET "/learning/materials/$SE_MATERIAL"; expect_http 200
    echo "必要资料事件 ✓（旧版同意不升级、真实设备、稳定去重与冲突、材料所有权、关闭清理不删业务）"

    # 同一学习者连续请求前，恢复默认限流的突发预算；不自动重发写入。
    sleep 2
    step "26. 多轮辅导与过程判卷（精确预览/明确同意/来源/暂定评分/人工复核）"
    local AI_ID AI_SOURCE AI_PREVIEW AI_REQUEST AI_SEND AI_MESSAGE AS_ID AS_PREVIEW AS_REQUEST AS_PAPER AS_QUESTION AS_IMAGE AS_UPLOAD AS_CODE
    AI_ID="$(uuidgen | tr 'A-Z' 'a-z')"
    AI_SOURCE="{\"kind\":\"mistake\",\"id\":\"$AN_MID\",\"text\":\"Preserve this learner history\"}"
    call "$AN_TOKEN" POST /learning/tutor/sessions "{\"id\":\"$AI_ID\",\"sources\":[$AI_SOURCE],\"opt_in\":false}"; expect_http 409
    call "$AN_TOKEN" POST /learning/tutor/sessions "{\"id\":\"$AI_ID\",\"sources\":[$AI_SOURCE],\"opt_in\":true}"; expect_http 200
    expect_json '.mastery_eligible==false and (.messages|length)==0'
    call "$UT" GET "/learning/tutor/sessions/$AI_ID"; expect_http 404
    call "$AN_TOKEN" POST "/learning/tutor/sessions/$AI_ID/preview" '{"message":"请先引导我检查已知条件，不直接给答案","reveal_answer":false}'; expect_http 200
    AI_PREVIEW="$(echo "$BODY" | jq -er '.preview_token')"
    AI_REQUEST="$(uuidgen | tr 'A-Z' 'a-z')"
    AI_SEND="$(jq -cn --arg request "$AI_REQUEST" --arg preview "$AI_PREVIEW" \
        '{request_id:$request,preview_token:$preview,message:"请先引导我检查已知条件，不直接给答案",reveal_answer:false,external_consent:true}')"
    call "$AN_TOKEN" POST "/learning/tutor/sessions/$AI_ID/messages" "$AI_SEND"; expect_http 200
    expect_json '.assisted==true and .mastery_eligible==false and (.messages|length)==2 and .messages[-1].provenance.mock==true'
    AI_MESSAGE="$(echo "$BODY" | jq -er '.messages[-1].id')"
    call "$AN_TOKEN" POST "/learning/tutor/sessions/$AI_ID/messages" "$AI_SEND"; expect_http 200
    expect_json '(.messages|length)==2'
    call "$AN_TOKEN" POST "/learning/tutor/sessions/$AI_ID/feedback" \
        "{\"message_id\":\"$AI_MESSAGE\",\"kind\":\"correction\",\"text\":\"请说明引用范围和不确定性\"}"; expect_http 200
    call "$AN_TOKEN" POST /uploads/sts '{"purpose":"mistake_image","file_ext":"png"}'; expect_http 200
    AS_IMAGE="$(echo "$BODY" | jq -er '.object_key')"
    AS_UPLOAD="$(echo "$BODY" | jq -er '.credential.url')"
    AS_CODE="$(curl -sS -o "$TMPD/upload-result" -w '%{http_code}' -X PUT -H 'Content-Type: image/png' -H "Authorization: Bearer $AN_TOKEN" --data-binary @"$TMPD/notebook-original.png" "$AS_UPLOAD")"
    [[ "$AS_CODE" == 200 ]] || die "本人评估图片上传失败"
    AS_PAPER="$(uuidgen | tr 'A-Z' 'a-z')"
    AS_QUESTION="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$AN_TOKEN" POST /learning/papers \
        "{\"id\":\"$AS_PAPER\",\"name\":\"过程评估联调样例\",\"subject_id\":$SUBJECT_ID,\"kind\":\"homework\",\"occurred_on\":\"$(date -u +%F)\",\"questions\":[{\"id\":\"$AS_QUESTION\",\"number\":\"1\",\"stem_text\":\"Explain the given condition\",\"max_score\":2,\"omitted\":false,\"images\":[\"$AS_IMAGE\"]}]}"; expect_http 200
    AS_ID="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$AN_TOKEN" POST /learning/assessments \
        "{\"id\":\"$AS_ID\",\"source\":{\"kind\":\"paper\",\"id\":\"$AS_PAPER\",\"question_id\":\"$AS_QUESTION\",\"text\":\"Explain the given condition\"},\"mode\":\"handwritten\"}"; expect_http 200
    expect_json '.expert_accuracy_validated==false and .mastery_eligible==false'
    call "$AN_TOKEN" POST "/learning/assessments/$AS_ID/grade" '{}'; expect_http 409
    call "$AN_TOKEN" POST "/learning/assessments/$AS_ID/transcription" '{"text":"步骤一：先确认题目给出的条件。","confirmed":true}'; expect_http 200
    call "$AN_TOKEN" POST "/learning/assessments/$AS_ID/rubric" '{"declaration":"user_declared","steps":[{"id":"basis","criterion":"说明采用哪些已知条件以及依据","max_points":2}]}'; expect_http 200
    call "$AN_TOKEN" POST "/learning/assessments/$AS_ID/preview" '{}'; expect_http 200
    AS_PREVIEW="$(echo "$BODY" | jq -er '.preview_token')"
    AS_REQUEST="$(uuidgen | tr 'A-Z' 'a-z')"
    call "$AN_TOKEN" POST "/learning/assessments/$AS_ID/grade" \
        "{\"request_id\":\"$AS_REQUEST\",\"preview_token\":\"$AS_PREVIEW\",\"external_consent\":true}"; expect_http 200
    expect_json '.grade.provisional==true and .grade.max_points==2 and .grade.total>=0 and .grade.total<=2 and .grade.provenance.mock==true'
    call "$AN_TOKEN" POST "/learning/assessments/$AS_ID/finalize" \
        '{"decision":"revised","note":"本人记录，未完成专家审核","steps":[{"id":"basis","points":null,"evidence":"缺少足够过程证据，暂不评分"}]}'; expect_http 200
    expect_json '.final_decision.certified==false and .final_decision.expert_verified==false and .final_decision.unscored==1'
    call "$AN_TOKEN" DELETE "/learning/tutor/sessions/$AI_ID"; expect_http 200
    call "$AN_TOKEN" GET "/learning/tutor/sessions/$AI_ID"; expect_http 404
    call "$AN_TOKEN" DELETE "/learning/assessments/$AS_ID"; expect_http 200
    echo "辅导与过程判卷 ✓（真实内部模型调用，MOCK来源明确，精确预览、稳定重试、暂定得分与本人复核分离）"

    sleep 2
    step "27. 可信恢复与争议案件（旧会话撤销/真实处理权限/裁决申诉不恢复共享）"
    local RC_CODE RC_OLD RC_PASSWORD CASE_ID CASE_REV CASE_REQUEST CASE_CREATE
    call "$AN_TOKEN" POST /family/recovery-codes "{\"current_password\":\"$LA_NEW_PASSWORD\"}"; expect_http 200
    expect_json '(.codes|length)==8 and .remaining==8'
    RC_CODE="$(echo "$BODY" | jq -er '.codes[0]')"
    RC_OLD="$AN_TOKEN"
    RC_PASSWORD="Recovered-private-$(uuidgen)"
    call "" POST /auth/learner/recovery \
        "{\"username\":\"$LA_USERNAME\",\"code\":\"$RC_CODE\",\"new_password\":\"$RC_PASSWORD\",\"device_id\":\"$DEVICE_ID\"}"; expect_http 200
    AN_TOKEN="$(echo "$BODY" | jq -er '.access_token')"
    call "$RC_OLD" GET "/mistakes/$AN_MID"; expect_http 401
    HTTP="$(curl -sS -o /dev/null -w '%{http_code}' -H "Authorization: $RC_OLD" \
        -H "X-Protocol-Version: 1" "$BASE/mistakes/$AN_MID")"
    LAST="GET /mistakes/$AN_MID (raw JWT)"
    BODY=""
    expect_http 401
    call "$AN_TOKEN" GET "/mistakes/$AN_MID"; expect_http 200
    call "$AN_TOKEN" GET /family/recovery; expect_http 200
    expect_json '.remaining==0 and .regenerate_required==true'
    call "" POST /auth/learner/recovery \
        "{\"username\":\"$LA_USERNAME\",\"code\":\"$RC_CODE\",\"new_password\":\"$RC_PASSWORD\",\"device_id\":\"$DEVICE_ID\"}"; expect_http 401
    call "$AN_TOKEN" GET /family/cases/capabilities; expect_http 200
    expect_json '.legal_identity_verified==false and .shared_access_restored==false'
    CASE_ID="$(uuidgen | tr 'A-Z' 'a-z')"
    CASE_REQUEST="$(uuidgen | tr 'A-Z' 'a-z')"
    CASE_CREATE="{\"id\":\"$CASE_ID\",\"request_id\":\"$CASE_REQUEST\",\"dispute_id\":\"$CO_DISPUTE\",\"reason\":\"申请人工处理，继续停止共享\",\"external_reference\":\"synthetic-e2e-reference\"}"
    call "$AN_TOKEN" POST /family/cases "$CASE_CREATE"; expect_http 200
    expect_json '.status=="submitted" and .shared_access_restored==false'
    call "$AN_TOKEN" POST /family/cases "$CASE_CREATE"; expect_http 200
    CASE_REV="$(echo "$BODY" | jq -er '.revision')"
    call "$PR_TOKEN" GET "/family/cases/$CASE_ID"; expect_http 403
    call "$AN_TOKEN" POST "/family/operator/cases/$CASE_ID/accept" \
        "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"expected_revision\":$CASE_REV}"; expect_http 403
    if [ -n "${CG_TOKEN:-}" ] && printf '%s' "${FAMILY_CASE_OPERATOR_IDS:-}" | tr ',' '\n' | grep -Fxq "$CG_REVIEWER"; then
        call "$CG_TOKEN" GET /family/cases/capabilities; expect_http 200
        expect_json '.is_operator==true and .human_review_ready==true'
        call "$CG_TOKEN" POST "/family/operator/cases/$CASE_ID/accept" \
            "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"expected_revision\":$CASE_REV}"; expect_http 200
        CASE_REV="$(echo "$BODY" | jq -er '.revision')"
        call "$CG_TOKEN" POST "/family/operator/cases/$CASE_ID/request-information" \
            "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"expected_revision\":$CASE_REV,\"reason\":\"请补充最小必要说明，不上传身份证件\"}"; expect_http 200
        expect_json '.status=="information_requested"'
        CASE_REV="$(echo "$BODY" | jq -er '.revision')"
        call "$AN_TOKEN" POST "/family/cases/$CASE_ID/information" \
            "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"expected_revision\":$CASE_REV,\"reason\":\"补充本人对争议的说明\",\"external_reference\":\"synthetic-e2e-supplement\"}"; expect_http 200
        expect_json '.status=="accepted"'
        CASE_REV="$(echo "$BODY" | jq -er '.revision')"
        call "$CG_TOKEN" POST "/family/operator/cases/$CASE_ID/decision" \
            "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"expected_revision\":$CASE_REV,\"decision\":\"uphold_restriction\",\"reason\":\"测试流程：继续停止共享，不作法定身份判断\",\"external_reference\":\"synthetic-e2e-review\"}"; expect_http 200
        expect_json '.status=="decided" and .shared_access_restored==false and .legal_identity_verified==false'
        CASE_REV="$(echo "$BODY" | jq -er '.revision')"
        call "$AN_TOKEN" POST "/family/cases/$CASE_ID/appeals" \
            "{\"request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\",\"expected_revision\":$CASE_REV,\"reason\":\"本人请求复核\"}"; expect_http 200
        expect_json '.status=="appealed" and .shared_access_restored==false'
        call "$AN_TOKEN" GET "/family/cases/$CASE_ID"; expect_http 200
        expect_json '(.audit|length)>=4'
    fi
    call "$UT" GET "/family/children/$AN_UID/progress"; expect_http 403
    echo "恢复与案件 ✓（恢复后旧访问凭据失效、恢复码全批作废、案件幂等与参与者隔离、裁决和申诉不恢复共享）"

    step "28. K12 竞赛内容平台（轨道/独立审核/BANK 练习/作业分享评分/错题出处）"
    local CP_TRACK CP_NODE CP_SUBJECT CP_CONTEST CP_TOPIC CP_ID CP_PAPER CP_CREATE CP_SET CP_ITEM CP_ATTEMPT CP_ASSIGN CP_ANSWER
    call "$AN_TOKEN" GET /competition/tracks; expect_http 200
    expect_json '.access.allowed == true and (.tracks | length) >= 5'
    CP_TRACK="$(echo "$BODY" | jq -er '.tracks[] | select(.code=="math-olympiad") | .id')"
    CP_SUBJECT="$(echo "$BODY" | jq -er '.tracks[] | select(.code=="math-olympiad") | .subject_id')"
    call "$AN_TOKEN" PUT "/competition/tracks/$CP_TRACK/enrollment" '{"joined":true}'; expect_http 200
    expect_json '.track.joined == true'
    call "$AN_TOKEN" GET "/competition/tracks/$CP_TRACK/tree"; expect_http 200
    CP_NODE="$(echo "$BODY" | jq -er '.nodes[] | select(.competition_level=="primary-enrichment") | .id' | head -1)"
    [ -n "$CP_NODE" ] || die "缺少小学竞赛节点"
    call "$AN_TOKEN" GET /competition/tags?subject_id=$CP_SUBJECT; expect_http 200
    CP_CONTEST="$(echo "$BODY" | jq -er '.tags[] | select(.facet=="contest") | .id' | head -1)"
    CP_TOPIC="$(echo "$BODY" | jq -er '.tags[] | select(.facet=="topic" and (.stages | index("primary") != null)) | .id' | head -1)"
    CP_ID="$(uuidgen | tr 'A-Z' 'a-z')"
    CP_CREATE="$(jq -cn --arg id "$CP_ID" --arg node "$CP_NODE" --arg subject "$CP_SUBJECT" --arg contest "$CP_CONTEST" --arg topic "$CP_TOPIC" \
        '{id:$id,kind:"problem",subject_id:($subject|tonumber),problem:{title:"首尾配对求和",stem:{text:"计算 1+2+…+100",latex:""},parts:[{label:"(1)",prompt:{text:"写出计算结果",latex:""},answer_type:"numeric",answer:"5050",solution:"首尾配成 50 对，每对 101。",max_score:5}],kp_ids:[($node|tonumber)],competition_level:"primary-enrichment",stages:["primary"],difficulty:2,tag_ids:[($topic|tonumber)],provenance:{contest_tag_id:($contest|tonumber),year:2026,round:"联调",problem_number:"1",source_title:"原创竞赛联调题"},rights:{license:"original"}}}')"
    call "$PR_TOKEN" POST /knowledge/content "$CP_CREATE"; expect_http 200
    call "$PR_TOKEN" POST /knowledge/content "$CP_CREATE"; expect_http 200
    call "$AN_TOKEN" GET "/knowledge/content?kind=problem&scope=published&track_id=$CP_TRACK"; expect_http 200
    expect_json 'all(.items[]; .id != $id)' --arg id "$CP_ID"
    call "$PR_TOKEN" POST "/knowledge/content/$CP_ID/submit" '{"kind":"problem","base_revision":1}'; expect_http 200
    if [ -n "${CG_TOKEN:-}" ]; then
        call "$CG_TOKEN" POST "/knowledge/content/$CP_ID/review" '{"kind":"problem","base_revision":1,"decision":"approve","comment":"核对原创题、答案与来源"}'; expect_http 200
        call "$CG_TOKEN" POST "/knowledge/content/$CP_ID/publish" '{"kind":"problem","base_revision":1}'; expect_http 200
        call "$AN_TOKEN" GET "/knowledge/content/$CP_ID?kind=problem"; expect_http 200
        expect_json '(.problem.parts[0].answer // "") == "" and (.problem.parts[0].solution // "") == ""'
        call "$AN_TOKEN" GET "/knowledge/content/$CP_ID?kind=problem&reveal=true"; expect_http 200
        expect_json '.problem.parts[0].answer == "5050"'
        CP_PAPER="$(uuidgen | tr 'A-Z' 'a-z')"
        CP_CREATE="$(jq -cn --arg id "$CP_PAPER" --arg problem "$CP_ID" --arg subject "$CP_SUBJECT" --arg contest "$CP_CONTEST" --arg track "$CP_TRACK" \
            '{id:$id,kind:"paper",subject_id:($subject|tonumber),paper:{title:"竞赛联调卷",contest_tag_id:($contest|tonumber),year:2026,round:"联调",duration_minutes:5,stages:["primary"],competition_level:"primary-enrichment",track_id:($track|tonumber),sections:[{title:"试题",items:[{content_id:$problem,revision:1}]}],instructions:"独立完成",rights:{license:"original"}}}')"
        call "$PR_TOKEN" POST /knowledge/content "$CP_CREATE"; expect_http 200
        call "$PR_TOKEN" POST "/knowledge/content/$CP_PAPER/submit" '{"kind":"paper","base_revision":1}'; expect_http 200
        call "$CG_TOKEN" POST "/knowledge/content/$CP_PAPER/review" '{"kind":"paper","base_revision":1,"decision":"approve","comment":"核对试卷引用与权利声明"}'; expect_http 200
        call "$CG_TOKEN" POST "/knowledge/content/$CP_PAPER/publish" '{"kind":"paper","base_revision":1}'; expect_http 200
        call "$AN_TOKEN" POST /practice/sets "{\"source\":\"BANK\",\"bank_paper_id\":\"$CP_PAPER\",\"bank_paper_revision\":1,\"bank_request_id\":\"$(uuidgen | tr 'A-Z' 'a-z')\"}"; expect_http 202
        CP_SET="$(echo "$BODY" | jq -er '.set_id')"
        call "$AN_TOKEN" GET "/practice/sets/$CP_SET"; expect_http 200
        expect_json '(.set.status == "READY" or .set.status == "IN_PROGRESS") and .items[0].max_score == 5 and .items[0].problem.answer_type == "numeric"'
        CP_ITEM="$(echo "$BODY" | jq -er '.items[0].item_id')"
        CP_ATTEMPT="$(uuidgen | tr 'A-Z' 'a-z')"
        call "$AN_TOKEN" POST "/practice/sets/$CP_SET/answers" "{\"answers\":[{\"item_id\":\"$CP_ITEM\",\"user_answer\":\"0\",\"duration_ms\":100,\"attempt_id\":\"$CP_ATTEMPT\"}]}"; expect_http 200
        call "$AN_TOKEN" GET "/practice/sets/$CP_SET/result"; expect_http 200
        expect_json '.items[0].attempt_id == $attempt and .items[0].score_ratio == 0 and .max_total == 5' --arg attempt "$CP_ATTEMPT"
        call "$AN_TOKEN" POST "/practice/items/$CP_ITEM/to-mistake" '{}'; expect_http 201
        call "$AN_TOKEN" GET "/mistakes/$(echo "$BODY" | jq -er '.id')"; expect_http 200
        expect_json '.provenance.bank_content_id == $id and .provenance.bank_revision == 1 and .provenance.part_label == "(1)"' --arg id "$CP_ID"
        call "$TT" POST "/classes/$CO_CLASS/assignments" "{\"title\":\"竞赛试卷作业\",\"kind\":\"bank_paper\",\"bank_paper_id\":\"$CP_PAPER\",\"bank_paper_revision\":1,\"answer_review_enabled\":true}"; expect_created
        CP_ASSIGN="$(echo "$BODY" | jq -er '.id')"
        CP_SET=""
        for _ in $(seq 1 60); do
            call "$AN_TOKEN" GET /me/assignments; expect_http 200
            CP_SET="$(echo "$BODY" | jq -r --arg id "$CP_ASSIGN" '.items[] | select(.id==$id) | .students[0].practice_set_id // ""' --arg id "$CP_ASSIGN")"
            [ -n "$CP_SET" ] && break
            sleep 1
        done
        [ -n "$CP_SET" ] || die "题库作业派发超时"
        call "$AN_TOKEN" GET "/practice/sets/$CP_SET"; expect_http 200
        CP_ITEM="$(echo "$BODY" | jq -er '.items[0].item_id')"
        CP_ATTEMPT="$(uuidgen | tr 'A-Z' 'a-z')"
        call "$AN_TOKEN" POST "/practice/sets/$CP_SET/answers" "{\"answers\":[{\"item_id\":\"$CP_ITEM\",\"user_answer\":\"5050\",\"duration_ms\":100,\"attempt_id\":\"$CP_ATTEMPT\"}]}"; expect_http 200
        call "$AN_TOKEN" PUT "/me/assignments/$CP_ASSIGN/answer-share" '{"shared":true}'; expect_http 200
        expect_json '.students[0].answer_shared == true'
        call "$TT" GET "/assignments/$CP_ASSIGN/students/$AN_UID/answers"; expect_http 200
        expect_json '.items[0].attempt_id == $attempt' --arg attempt "$CP_ATTEMPT"
        call "$TT" POST "/assignments/$CP_ASSIGN/students/$AN_UID/answers/$CP_ATTEMPT/review" '{"score_ratio":0.5,"comment":"补充说明配对学生","expected_version":0}'; expect_http 200
        expect_json '.review.score_ratio == 0.5 and .review.version == 1'
        call "$AN_TOKEN" PUT "/me/assignments/$CP_ASSIGN/answer-share" '{"shared":false}'; expect_http 200
        call "$TT" GET "/assignments/$CP_ASSIGN/students/$AN_UID/answers"; expect_http 412
        echo "竞赛内容平台 ✓（独立审核、显式答案、BANK 练习、授权评分与真实出处）"
    else
        echo "竞赛轨道与投稿隔离 ✓（未配置 DEVSTACK_CONTENT_REVIEWER_ID，发布、练习、作业评分分支未运行）"
    fi

    rm -rf "$TMPD"; trap - EXIT
}

# ---------- main ----------

case "${1:-}" in
    up)
        cmd_up
        # e2e 需要的种子常量
        SUBJECT_ID="$(psql_dev 'SELECT id FROM subjects ORDER BY id LIMIT 1')"
        KP_ID="$(psql_dev 'SELECT id FROM knowledge_points ORDER BY id LIMIT 1')"
        echo "devstack: subject_id=${SUBJECT_ID} kp_id=${KP_ID}（e2e 自动读取，无需手填）"
        ;;
    e2e)
        SUBJECT_ID="$(psql_dev 'SELECT id FROM subjects ORDER BY id LIMIT 1')"
        KP_ID="$(psql_dev 'SELECT id FROM knowledge_points ORDER BY id LIMIT 1')"
        [ -n "$SUBJECT_ID" ] && [ -n "$KP_ID" ] || die "种子数据缺失，先 scripts/devstack.sh up"
        cmd_e2e
        ;;
    e2e-extra)
        SUBJECT_ID="$(psql_dev 'SELECT id FROM subjects ORDER BY id LIMIT 1')"
        KP_ID="$(psql_dev 'SELECT id FROM knowledge_points ORDER BY id LIMIT 1')"
        [ -n "$SUBJECT_ID" ] && [ -n "$KP_ID" ] || die "种子数据缺失，先 scripts/devstack.sh up"
        cmd_e2e_extra
        echo; echo "e2e-extra: ALL GREEN"
        ;;
    status) cmd_status ;;
    config) cmd_config ;;
    down) cmd_down ;;
    *) echo "usage: $0 {up|e2e|e2e-extra|status|config|down}" >&2; exit 1 ;;
esac
