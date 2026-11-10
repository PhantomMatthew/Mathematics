// Package pipeline 变式题生成管线（ARCHITECTURE.md §9.3）。
// 状态机：PENDING → GENERATING → VERIFYING → DONE / FAILED（回队重试 ≤ 2 次）
// 验证策略：格式校验（程序化）→ SimHash 去重 → embedding 语义去重（pgvector，可降级）→ 交叉模型验证（provider 错开）。
package pipeline

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/pgvector/pgvector-go"

	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
	"github.com/phantommatthew/mathematics/services/practice/internal/dedup"
	"github.com/phantommatthew/mathematics/services/practice/internal/grading"
	"github.com/phantommatthew/mathematics/services/practice/internal/prompts"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

// maxRetries 交叉验证不一致时的重生成上限（§9.3）
const maxRetries = 2

// simhashThreshold 近似重复海明距离阈值
const simhashThreshold = 3

// defaultSemanticThreshold 语义去重余弦相似度阈值（§9.3 第④层增强）：
// 最近邻相似度 > 阈值判重复丢弃。可用 PRACTICE_SEMDUP_THRESHOLD 环境变量覆盖（main 注入）。
const defaultSemanticThreshold = 0.92

// LLMClient 抽象 llm-gateway gRPC 客户端，便于测试替换。
type LLMClient interface {
	// taskType: generate_variant / verify_answer（路由由网关按任务类型决定）
	// excludeProvider: 交叉验证硬约束——排除生成方
	Chat(ctx context.Context, taskType, excludeProvider, system, user, jsonSchema string) (content string, provider string, err error)
}

// Embedder 语义去重向量化（llm-gateway EMBED 任务）。可为 nil：
// 未配置/调用失败时降级为仅 SimHash 去重，embedding 存 NULL，不阻塞生成。
type Embedder interface {
	Embed(ctx context.Context, text string) ([]float32, error)
}

// MistakeLoader 跨服务取错题内容（mistake-svc gRPC 客户端实现）。
// practice-svc 禁止直连 mistake-svc 的库（§5.3 数据归属规则）。
type MistakeLoader interface {
	GetContent(ctx context.Context, userID, mistakeID uuid.UUID) (subjectID int16, kpIDs []int64, content []byte, err error)
}

// KpPathfinder 知识点路径查询（knowledge-svc gRPC 客户端实现）。
// 可为 nil：查不到路径时生成 prompt 的 KpPath 留空（增强信息，不阻断生成）。
type KpPathfinder interface {
	GetPath(ctx context.Context, userID uuid.UUID, kpID int64) (string, error)
}

// Store 管线的持久化依赖（sqlc Queries 的超集接口，便于测试）。
type Store interface {
	GetLatestSubjectTemplate(ctx context.Context, arg sqlcdb.GetLatestSubjectTemplateParams) (sqlcdb.PromptTemplate, error)
	MarkGenerationTaskVerifying(ctx context.Context, arg sqlcdb.MarkGenerationTaskVerifyingParams) error
	MarkGenerationTaskDone(ctx context.Context, id uuid.UUID) error
	RetryGenerationTask(ctx context.Context, arg sqlcdb.RetryGenerationTaskParams) error
	FailGenerationTask(ctx context.Context, arg sqlcdb.FailGenerationTaskParams) error
	InsertGeneratedProblem(ctx context.Context, arg sqlcdb.InsertGeneratedProblemParams) (sqlcdb.InsertGeneratedProblemRow, error)
	ListSimhashesForMistake(ctx context.Context, mistakeID pgtype.UUID) ([]pgtype.Int8, error)
	// FindSimilarProblem 语义去重最近邻查询（pgvector 余弦）；无候选返回 pgx.ErrNoRows
	FindSimilarProblem(ctx context.Context, arg sqlcdb.FindSimilarProblemParams) (sqlcdb.FindSimilarProblemRow, error)
}

type Pipeline struct {
	store    Store
	llm      LLMClient
	mistakes MistakeLoader
	kp       KpPathfinder
	subjects subjectprofile.Provider

	embedder          Embedder // nil = 仅 SimHash 去重（语义层整体降级）
	semanticThreshold float64  // 余弦相似度阈值，缺省 defaultSemanticThreshold
}

func New(store Store, llm LLMClient, mistakes MistakeLoader, kp KpPathfinder) *Pipeline {
	return &Pipeline{store: store, llm: llm, mistakes: mistakes, kp: kp, semanticThreshold: defaultSemanticThreshold}
}

func (p *Pipeline) WithSubjectProvider(provider subjectprofile.Provider) *Pipeline {
	p.subjects = provider
	return p
}

// WithEmbedder 接入语义去重（§9.3 第④层增强）。embedder 为 nil 时保持仅 SimHash。
// threshold ≤ 0 时用默认值。
func (p *Pipeline) WithEmbedder(e Embedder, threshold float64) *Pipeline {
	p.embedder = e
	if threshold > 0 {
		p.semanticThreshold = threshold
	}
	return p
}

type mistakeContent struct {
	Stem     string `json:"stem_text"`
	Solution string `json:"analysis"`
	Answer   string `json:"answer"`
}

// ProcessTask 处理一个生成任务。返回 nil 表示任务已闭环（DONE 或 FAILED/回队）。
func (p *Pipeline) ProcessTask(ctx context.Context, task sqlcdb.GenerationTask) error {
	// ① 特征提取：取原题内容与知识点标注
	subjectID, kpIDs, rawContent, err := p.mistakes.GetContent(ctx, task.UserID, task.MistakeID)
	if err != nil {
		return p.fail(ctx, task, "load mistake: "+err.Error())
	}
	var mc mistakeContent
	if err := json.Unmarshal(rawContent, &mc); err != nil {
		return p.fail(ctx, task, "parse mistake content: "+err.Error())
	}
	if p.subjects == nil {
		return p.fail(ctx, task, "subject provider not configured")
	}
	profile, err := p.subjects.GetSubjectProfile(ctx, task.UserID, subjectID)
	if err != nil {
		return p.retryOrFail(ctx, task, "load subject profile: "+err.Error())
	}
	if profile.ID != subjectID || profile.Name == "" {
		return p.fail(ctx, task, "invalid subject profile")
	}

	// 知识点路径（增强上下文）：查询失败降级留空，不阻断生成
	kpPath := ""
	if p.kp != nil && len(kpIDs) > 0 {
		if path, err := p.kp.GetPath(ctx, task.UserID, kpIDs[0]); err != nil {
			log.Printf("kp path lookup failed (task %s): %v", task.ID, err)
		} else {
			kpPath = path
		}
	}

	// ② 渲染生成 prompt（版本化模板）
	templateID := task.TemplateID.String
	// Legacy tasks selected math_variant before their source subject was loaded.
	if templateID == "" || (templateID == "math_variant" && profile.Comparison != subjectprofile.MathComparison) {
		templateID = "subject_variant"
	}
	tmpl, err := p.store.GetLatestSubjectTemplate(ctx, sqlcdb.GetLatestSubjectTemplateParams{
		ID: templateID, SubjectID: pgtype.Int2{Int16: subjectID, Valid: true},
	})
	if errors.Is(err, pgx.ErrNoRows) && templateID == "math_variant" {
		tmpl, err = p.store.GetLatestSubjectTemplate(ctx, sqlcdb.GetLatestSubjectTemplateParams{
			ID: "subject_variant", SubjectID: pgtype.Int2{Int16: subjectID, Valid: true},
		})
	}
	if err != nil {
		return p.fail(ctx, task, "load template: "+err.Error())
	}
	if tmpl.SubjectID.Valid && tmpl.SubjectID.Int16 != subjectID {
		return p.fail(ctx, task, "template subject mismatch")
	}
	userPrompt, err := prompts.Render(tmpl.Content, prompts.VariantContext{
		SubjectName: profile.Name,
		KpPath:      kpPath,
		N:           int(task.Count),
		Stem:        mc.Stem,
		Solution:    mc.Solution,
	})
	if err != nil {
		return p.fail(ctx, task, "render prompt: "+err.Error())
	}

	// ③ 生成（记录 provider，供交叉验证排除）
	genContent, genProvider, err := p.llm.Chat(ctx, "generate_variant", "",
		fmt.Sprintf("你是一位资深%s教师，按用户要求生成变式题，只输出 JSON。\n%s",
			profile.Name, profile.GenerationInstructions), userPrompt, prompts.VariantListSchema)
	if err != nil {
		return p.retryOrFail(ctx, task, "generate: "+err.Error())
	}
	if err := p.store.MarkGenerationTaskVerifying(ctx,
		sqlcdb.MarkGenerationTaskVerifyingParams{ID: task.ID, Provider: pgtype.Text{String: genProvider, Valid: true}}); err != nil {
		return fmt.Errorf("mark verifying: %w", err)
	}

	variants, err := prompts.ParseVariants(genContent)
	if err != nil || len(variants) == 0 {
		return p.retryOrFail(ctx, task, "parse variants: "+fmt.Sprint(err))
	}

	existing, err := p.store.ListSimhashesForMistake(ctx, pgtype.UUID{Bytes: task.MistakeID, Valid: true})
	if err != nil {
		return fmt.Errorf("list simhashes: %w", err)
	}

	// ④ 逐题：格式校验 → SimHash 去重 → 语义去重（embedding 余弦）→ 交叉验证（不一致走仲裁）→ 入库
	kept := 0
	for _, v := range variants {
		ok, method, emb := p.processVariant(ctx, task, profile, v, genProvider, existing)
		if !ok {
			continue
		}
		if err := p.storeVariant(ctx, task, v, method, subjectID, emb); err != nil {
			log.Printf("store variant: %v", err)
			continue
		}
		kept++
	}

	if kept == 0 {
		return p.retryOrFail(ctx, task, "all variants rejected (format/dup/verify)")
	}
	return p.store.MarkGenerationTaskDone(ctx, task.ID)
}

// processVariant 返回 (是否保留, 验证方式 CROSS_MODEL/ARBITRATED, 题干 embedding)。
// embedding 为 nil 表示语义层降级（embedder 未配置或调用失败），入库存 NULL。
func (p *Pipeline) processVariant(ctx context.Context, task sqlcdb.GenerationTask, profile subjectprofile.Profile, v prompts.Variant, genProvider string, existing []pgtype.Int8) (bool, string, []float32) {
	// 第 1 层：格式校验
	if err := prompts.ValidateFormat(v); err != nil {
		return false, "", nil
	}
	// 第 2 层：SimHash 去重（对同错题已有变式）
	h := dedup.SimHash64(v.Stem)
	for _, e := range existing {
		if e.Valid && dedup.IsNearDuplicate(h, uint64(e.Int64), simhashThreshold) {
			return false, "", nil
		}
	}
	// 第 2.5 层：embedding 语义去重（pgvector 余弦最近邻，§9.3 第④层增强）。
	// 在交叉验证之前拦截语义重复，避免为重复题浪费验证调用。
	emb, dup := p.semanticDedup(ctx, task, v.Stem)
	if dup {
		return false, "", nil
	}
	// 第 3 层：交叉模型验证（provider ≠ 生成方，硬约束）
	sys, user := prompts.BuildVerifyMessages(profile, v)
	verifyRaw, _, err := p.llm.Chat(ctx, "verify_answer", genProvider, sys, user, "")
	if err != nil {
		log.Printf("verify call failed (task %s): %v", task.ID, err)
		return false, "", nil // 验证通道故障宁可丢弃，不入库未验证题
	}
	verifyAnswer, err := prompts.ParseVerifyAnswer(verifyRaw)
	if err != nil {
		return false, "", nil
	}
	if grading.EqualFor(profile, v.Answer, verifyAnswer, len(v.Options) > 0) {
		return true, "CROSS_MODEL", emb
	}
	// 答案不一致 → 仲裁（§9.3）：reasoner 级模型独立求解，与生成方一致才保留。
	// 不排除生成方 provider：仲裁与生成是不同模型（独立推理链），且仲裁路由只有
	// deepseek-reasoner 一档，排除后无模型可用。
	arbRaw, _, err := p.llm.Chat(ctx, "arbitration", "", sys, user, "")
	if err != nil {
		log.Printf("arbitration call failed (task %s): %v", task.ID, err)
		return false, "", nil
	}
	arbAnswer, err := prompts.ParseVerifyAnswer(arbRaw)
	if err != nil {
		return false, "", nil
	}
	if !grading.EqualFor(profile, v.Answer, arbAnswer, len(v.Options) > 0) {
		return false, "", nil // 生成方答案被仲裁否决
	}
	return true, "ARBITRATED", emb
}

// semanticDedup 第④层语义增强：题干向量化后与同错题已有 embedding 做余弦查重。
// 返回 (embedding, 是否重复)。embedder 未配置 / EMBED 调用失败 / 查重查询失败
// 均降级放行（embedding 为 nil 存 NULL，仅靠 SimHash），不阻塞生成。
func (p *Pipeline) semanticDedup(ctx context.Context, task sqlcdb.GenerationTask, stem string) ([]float32, bool) {
	if p.embedder == nil {
		return nil, false
	}
	emb, err := p.embedder.Embed(ctx, stem)
	if err != nil {
		log.Printf("embed call failed (task %s), degrade to simhash-only: %v", task.ID, err)
		return nil, false
	}
	row, err := p.store.FindSimilarProblem(ctx, sqlcdb.FindSimilarProblemParams{
		MistakeID: pgtype.UUID{Bytes: task.MistakeID, Valid: true},
		Embedding: pgvector.NewVector(emb),
	})
	if err != nil {
		if !errors.Is(err, pgx.ErrNoRows) {
			log.Printf("semantic dedup query failed (task %s), degrade: %v", task.ID, err)
		}
		return emb, false // 无候选（ErrNoRows）或查询故障：放行
	}
	if row.Similarity > p.semanticThreshold {
		log.Printf("semantic duplicate dropped (task %s, problem %s): similarity %.4f > %.2f",
			task.ID, row.ID, row.Similarity, p.semanticThreshold)
		return emb, true
	}
	return emb, false
}

func (p *Pipeline) storeVariant(ctx context.Context, task sqlcdb.GenerationTask, v prompts.Variant, method string, subjectID int16, emb []float32) error {
	content, _ := json.Marshal(map[string]any{
		"stem_text": v.Stem,
		"options":   v.Options,
		"answer":    v.Answer,
		"analysis":  v.Solution,
	})
	confidence := 0.5
	switch method {
	case "CROSS_MODEL":
		confidence = 0.9
	case "ARBITRATED":
		confidence = 0.75
	}
	hash := int64(dedup.SimHash64(v.Stem))
	_, err := p.store.InsertGeneratedProblem(ctx, sqlcdb.InsertGeneratedProblemParams{
		TaskID:          pgtype.UUID{Bytes: task.ID, Valid: true},
		UserID:          task.UserID,
		MistakeID:       pgtype.UUID{Bytes: task.MistakeID, Valid: true},
		SubjectID:       pgtype.Int2{Int16: subjectID, Valid: true},
		Content:         content,
		ConfidenceScore: pgtype.Float4{Float32: float32(confidence), Valid: true},
		VerifyMethod:    pgtype.Text{String: method, Valid: true},
		Simhash:         pgtype.Int8{Int64: hash, Valid: true},
		Embedding:       vecPtr(emb), // nil = 语义层降级，存 NULL
	})
	return err
}

// vecPtr []float32 → 可空 pgvector 参数。零值 pgvector.Vector 经 driver.Valuer
// 编成 '[]' 而非 NULL（VECTOR(1024) 会维度报错），故降级路径必须传 nil 指针。
func vecPtr(emb []float32) *pgvector.Vector {
	if len(emb) == 0 {
		return nil
	}
	v := pgvector.NewVector(emb)
	return &v
}

func (p *Pipeline) retryOrFail(ctx context.Context, task sqlcdb.GenerationTask, reason string) error {
	if int(task.RetryCount) < maxRetries {
		return p.store.RetryGenerationTask(ctx, sqlcdb.RetryGenerationTaskParams{
			ID: task.ID, Error: pgtype.Text{String: reason, Valid: true},
		})
	}
	return p.fail(ctx, task, reason+" (retries exhausted)")
}

func (p *Pipeline) fail(ctx context.Context, task sqlcdb.GenerationTask, reason string) error {
	return p.store.FailGenerationTask(ctx, sqlcdb.FailGenerationTaskParams{
		ID: task.ID, Error: pgtype.Text{String: reason, Valid: true},
	})
}
