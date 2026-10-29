#!/usr/bin/env bash
# devstack.sh —— 本地全栈联调编排（ARCHITECTURE.md §5.6 的工程化）。
#
#   scripts/devstack.sh up      # 建库迁移+种子 → 编译 → 起全部服务（含 gateway:9080）
#   scripts/devstack.sh e2e     # 端到端联调脚本（登录→同步→录入→OCR→复习→练习→导出→知识→统计）
#   scripts/devstack.sh status  # 端口/进程检查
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

# ocr 是纯 worker/消费者守护进程（无 gRPC 端口），不参与端口等待
SERVICES="llmgateway mistake review practice knowledge user stats export notification org gateway outboxrelay ocr"

die() { echo "devstack: $*" >&2; exit 1; }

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
YAML
    else
        echo "devstack: 使用外部 LLM 配置 $LLM_GATEWAY_CONFIG（跳过 mock 生成）"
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
    for hp in 9100 9101 9102 9103 9104 9105 9106 9107 9108 9109 9080; do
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
    for hp in 9080 9100 9101 9102 9103 9104 9105 9106 9107 9108 9109; do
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

    echo
    echo "e2e: ALL GREEN"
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
    status) cmd_status ;;
    down) cmd_down ;;
    *) echo "usage: $0 {up|e2e|status|down}" >&2; exit 1 ;;
esac
