# 构建与开发工具（MVP 阶段）
PROTOC_GEN_GO      := $(shell which protoc-gen-go)
PROTOC_GEN_GO_GRPC := $(shell which protoc-gen-go-grpc)

.PHONY: proto build test fmt migrate-up migrate-down seed-validate compose-up compose-down devstack-up devstack-e2e devstack-e2e-extra devstack-down flutter-analyze flutter-test flutter-smoke flutter-apk flutter-linux

## 重新生成 protobuf 代码（proto/ → gen/）
proto:
	rm -rf gen && mkdir -p gen
	protoc --proto_path=proto \
	  --go_out=gen --go_opt=paths=source_relative \
	  --go-grpc_out=gen --go-grpc_opt=paths=source_relative \
	  $$(find proto -name '*.proto')

build:
	go build ./...

test:
	go test ./...

fmt:
	gofmt -w pkg services cmd
	go vet ./...

MIGRATE ?= migrate
DATABASE_URL ?= postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable

migrate-up:
	$(MIGRATE) -path db/migrations -database "$(DATABASE_URL)" up

migrate-down:
	$(MIGRATE) -path db/migrations -database "$(DATABASE_URL)" down 1

## 校验种子数据（SEED_FORMAT.md §6）
seed-validate:
	go run ./cmd/seedctl validate ./seed

## 启动 llm-gateway（需先 cp config.example.yaml config.yaml 并填 key）
run-llmgateway:
	go run ./services/llmgateway/cmd

COMPOSE := docker compose -f deploy/compose/docker-compose.yml

## 起本地开发依赖（PostgreSQL / Redis / Nacos，见 deploy/compose/docker-compose.yml）
compose-up:
	$(COMPOSE) up -d

compose-down:
	$(COMPOSE) down

## 全栈联调（scripts/devstack.sh；复用 docker 中间件容器 + mock LLM，gateway 9080）
devstack-up:
	scripts/devstack.sh up

## 端到端联调（登录/同步/录入 OCR/复习/练习/导出/知识/统计 + 扩展：多教材/头像/班级/部分得分/通知偏好/标签搜索批量）
devstack-e2e:
	scripts/devstack.sh e2e

## 仅跑扩展 e2e 步骤 9-28（含 K12、家庭、分析报告、会话、事件、辅导评估、恢复、案件与竞赛，调试用）
devstack-e2e-extra:
	scripts/devstack.sh e2e-extra

devstack-down:
	scripts/devstack.sh down

## Flutter 并行客户端（clients/flutter）
flutter-analyze:
	cd clients/flutter && flutter analyze

flutter-test:
	cd clients/flutter && flutter test

## 需 devstack 与 mistake-pg 容器；使用临时本地库，不修改客户端生产数据
flutter-smoke:
	cd clients/flutter && dart run tool/backend_smoke.dart

## 使用项目内镜像 init 脚本，优先采用 flutter config 的 JDK，不在仓库写死本机路径
flutter-apk:
	@JDK_DIR="$$(flutter config --list 2>/dev/null | awk -F': ' '/jdk-dir:/ {print $$2}')"; \
	if [ -n "$$JDK_DIR" ] && [ "$$JDK_DIR" != "(Not set)" ]; then \
		export JAVA_HOME="$$JDK_DIR"; export PATH="$$JAVA_HOME/bin:$$PATH"; \
	fi; \
	cd clients/flutter/android && ./gradlew --init-script ../tool/gradle-mirrors.init.gradle :app:assembleDebug

## 在 Linux 主机构建 Flutter GTK 客户端
flutter-linux:
	cd clients/flutter && flutter build linux --debug
