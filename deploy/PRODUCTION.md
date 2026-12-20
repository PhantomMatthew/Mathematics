# 生产部署清单

`deploy/compose/docker-compose.yml` 是**本地开发栈**（默认口令、无 TLS、端口绑 127.0.0.1），
禁止原样用于生产。生产上线前逐项核对本清单。

## 1. 凭证与密钥

- [ ] `JWT_SECRET`：≥32 字节随机值（`openssl rand -base64 48`）。非 dev 模式下缺失/
      过短/等于已知 dev 值时服务拒绝启动（fail-closed），但仍须独立于任何公开材料。
- [ ] 数据库 / Redis / 对象存储口令全部更换为强随机值，禁止沿用 compose 默认值
      （postgres/postgres 等）。dev 环境对象存储是 devstack 拉的 SeaweedFS 容器
      （身份文件固定 minioadmin/minioadmin，仅本地回环可用；compose 栈内并无 MinIO），
      生产换正式 S3/兼容服务凭证。
- [ ] LLM 供应商 key（DeepSeek / Qwen / Kimi / GLM）经 `LLM_GATEWAY_CONFIG` 指向的 yaml 配置，
      key 用 `${ENV_VAR}` 间接引用，不写入仓库。
- [ ] `AUTH_DEV_MODE` **不得设置**（缺省即关闭；设了 `true` 会放行 x-user-id 伪造身份）。
- [ ] 短信供应商（阿里云/腾讯云）正式签名与模板；dev 的 LogSender 仅本地用。
- [ ] Mathpix key（如启用付费 OCR 供应商）；PaddleOCR sidecar 配 `OCR_SIDECAR_TOKEN`
      强随机值（ocr-svc 与 sidecar 两侧一致），否则 sidecar 无鉴权且 image_url 直通
      拉图是 SSRF 通道。

## 2. 网络与暴露面

- [ ] 仅 API 网关（APISIX 数据面，9080）对公网；业务 gRPC 服务、Postgres、Redis、
      Kafka、Nacos、对象存储一律不暴露公网（安全组/防火墙白名单）。
      **9180 是 APISIX Admin API（可改写全量路由，等同网关控制权），严禁出内网**——
      生产绑 127.0.0.1 或仅内网可达 + 强 admin key，路由表见 deploy/apisix/apisix.yaml
      （standalone 模式单一路由 HTTP 转发到 edge-gateway:9080）。
- [ ] APISIX 启用 TLS（证书自动续期），强制 HTTPS；HSTS。
- [ ] APISIX 启用 `jwt-auth` 插件校验终端令牌（consumer secret 与 `JWT_SECRET`
      一致，`/auth/*` 登录注册端点拆路由豁免）；接口限流主防线已在 Go 网关
      `services/gateway` ratelimit.go 落地（§11.2 令牌桶，`GATEWAY_RATE_LIMIT_*`
      可调），APISIX `limit-count` 仅作可选外层兜底——两者同开须协调阈值，
      避免双限流误伤。
- [ ] `GATEWAY_TRUSTED_PROXIES` 配为 APISIX/负载均衡出口 CIDR，网关才采信
      X-Forwarded-For（限流 IP 键）。
- [ ] llm-gateway 仅内部可达（不挂网关）：已强制 internal 服务间令牌鉴权
      （终端用户 access token 直连会被拒），生产绑内网地址。
- [ ] 服务间 gRPC TLS：`GRPC_TLS_CERT_FILE`/`GRPC_TLS_KEY_FILE`（服务端）与
      `GRPC_TLS_CA_FILE`（+可选 `GRPC_TLS_SERVER_NAME`，客户端）成组配置，
      两侧须同时切换；仅配一侧会握手失败或拒绝启动（fail-closed）。缺省明文，
      仅限同主机回环/隔离内网。

## 3. 数据与存储

- [ ] Postgres：独立实例/ RDS，开启 TLS 连接、自动备份与 PITR；迁移用
      `db/migrations`（000001 起按序），上线前在预发库演练。
- [ ] 对象存储：生产 S3/兼容服务，私有桶 + 网关代理读（已实现按扩展名强制
      Content-Type + nosniff）；配置生命周期策略与版本保护。
- [ ] Redis：持久化 + 密码；复习提醒延迟队列数据可重建，但登录态丢失会全员掉线。

## 4. 应用配置

- [ ] `JWT_ACCESS_TTL`：缺省 30m，可按需调整（≤24h 上限，超了回退缺省）。
- [ ] Kafka：生产集群 ≥3 broker，topic 副本因子 ≥2；事件链路含死信出口。
      **关闭 auto-create**（`KAFKA_AUTO_CREATE_TOPICS_ENABLE=false`，compose 里
      为开发便利开了 `true`），topic 由运维预创建并显式配分区/副本，防止拼错
      topic 名静默建出单分区单副本的裸奔 topic。
      `KAFKA_TOPIC_PREFIX` 生产默认留空（无前缀）；仅在多套环境共享同一
      broker 时设置（如 devstack 用 `dev.`），设了就要全服务一致。
- [ ] 导出服务：预装 typst 与 Noto Sans SC 字体（或设 `TYPST_BIN`/`EXPORT_FONT_PATH`）；
      沙箱已内置（--root 锁目录、禁 @preview/#import/#include/#eval 注入）。
- [ ] OCR：`OCR_PROVIDER=mathpix`（付费）、`paddleocr`（自建 sidecar，建议 GPU）、`kimi` 或 `glm`（视觉模型）。Kimi 配置 `MOONSHOT_API_KEY`/`KIMI_API_KEY`，GLM 配置 `GLM_API_KEY`/`ZAI_API_KEY`；模型和完整接口地址分别可用 `KIMI_OCR_MODEL`/`KIMI_OCR_ENDPOINT`、`GLM_OCR_MODEL`/`GLM_OCR_ENDPOINT` 覆盖。
- [ ] OTEL tracing 端点、Nacos 生产集群（开鉴权）。LLM 路由热更新需发布包含
      `routes:` 的 YAML，并设置 `LLM_GATEWAY_CONFIG_DATA_ID`；命名空间、鉴权沿用
      `NACOS_NAMESPACE` / `NACOS_USERNAME` / `NACOS_PASSWORD`，分组可用
      `NACOS_CONFIG_GROUP` 覆盖（默认 `DEFAULT_GROUP`）。启动时拉取失败或配置无效会拒绝启动，
      运行中无效变更只记错误并保留当前路由。未设置 data ID 时沿用本地 YAML。

## 5. 客户端发布

- [ ] iOS/Android release 包指向生产网关域名；确认客户端静态数据保护项
      （Keychain/EncryptedSharedPreferences）已启用。Android 将 Firebase 项目的
      `google-services.json` 放到 `clients/android/androidApp/`（勿提交公开仓库），并配置通知权限。
- [ ] 推送：`PUSH_PROVIDER=http`（缺省 `mock` 仅用于开发），至少配置一套真实供应商；
      未配置平台会投递失败，不会静默记为成功。APNs 配 `APNS_KEY_ID`、`APNS_TEAM_ID`、
      `APNS_BUNDLE_ID`、`APNS_SANDBOX` 及 `APNS_PRIVATE_KEY`（或 `_BASE64` / `_FILE`，PKCS#8 PEM）。
      FCM 配 `FCM_SERVICE_ACCOUNT_JSON`（或 `_BASE64` / `_FILE`），服务账号须有 Firebase Cloud Messaging
      权限。私钥只经密钥管理挂载，禁止写入镜像或仓库；分别用 sandbox/测试项目验证后再切生产。
      原生 iOS 令牌使用 `ios`（APNs），Flutter iOS 的 FCM 令牌使用 `fcm_ios`；二者不可混用。
      FCM 消息同时带 Android HIGH priority 和 APNs content-available，客户端负责本地展示与同步。
