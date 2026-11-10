package pipeline

import (
	"context"
	"encoding/json"
	"fmt"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
	"github.com/phantommatthew/mathematics/services/practice/internal/dedup"
	"github.com/phantommatthew/mathematics/services/practice/internal/prompts"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

// ---- fakes ----

type fakeLLM struct {
	genResponse   string
	genErr        error
	verifyAnswers map[string]string // stem → 验证模型独立求解的答案
	arbAnswers    map[string]string // stem → 仲裁模型独立求解的答案（nil → 仲裁报错，题被丢弃）
	verifyErr     error
	lastExclude   string // 记录最后一次 verify 的 exclude_provider
	lastGenUser   string // 记录生成 prompt（KpPath 断言用）
	systems       map[string]string
}

func (f *fakeLLM) Chat(_ context.Context, taskType, excludeProvider, system, user, _ string) (string, string, error) {
	if f.systems == nil {
		f.systems = make(map[string]string)
	}
	f.systems[taskType] = system
	if taskType == "generate_variant" {
		f.lastGenUser = user
		return f.genResponse, "deepseek", f.genErr
	}
	// verify / arbitration：从 user prompt 里提取 stem 做 key（测试够用）
	f.lastExclude = excludeProvider
	if f.verifyErr != nil {
		return "", "", f.verifyErr
	}
	answers := f.verifyAnswers
	provider := "qwen"
	if taskType == "arbitration" {
		if f.arbAnswers == nil {
			return "", "", fmt.Errorf("no fake arbitration answer")
		}
		answers = f.arbAnswers
		provider = "deepseek-reasoner"
	}
	for stem, ans := range answers {
		if contains(user, stem) {
			return fmt.Sprintf(`{"answer": %q}`, ans), provider, nil
		}
	}
	return "", "", fmt.Errorf("no fake answer")
}

func contains(s, sub string) bool {
	return len(sub) > 0 && len(s) >= len(sub) && (func() bool {
		for i := 0; i+len(sub) <= len(s); i++ {
			if s[i:i+len(sub)] == sub {
				return true
			}
		}
		return false
	})()
}

type fakeStore struct {
	template      sqlcdb.PromptTemplate
	problems      []sqlcdb.InsertGeneratedProblemParams
	simhashes     []pgtype.Int8
	similar       *sqlcdb.FindSimilarProblemRow // 非 nil = 语义最近邻查询命中该行
	done          bool
	retried       bool
	failed        bool
	failErr       string
	verifySet     bool
	provider      string
	templateQuery sqlcdb.GetLatestSubjectTemplateParams
}

func (s *fakeStore) GetLatestSubjectTemplate(_ context.Context, arg sqlcdb.GetLatestSubjectTemplateParams) (sqlcdb.PromptTemplate, error) {
	s.templateQuery = arg
	return s.template, nil
}
func (s *fakeStore) MarkGenerationTaskVerifying(_ context.Context, arg sqlcdb.MarkGenerationTaskVerifyingParams) error {
	s.verifySet = true
	s.provider = arg.Provider.String
	return nil
}
func (s *fakeStore) MarkGenerationTaskDone(context.Context, uuid.UUID) error {
	s.done = true
	return nil
}
func (s *fakeStore) RetryGenerationTask(_ context.Context, arg sqlcdb.RetryGenerationTaskParams) error {
	s.retried = true
	s.failErr = arg.Error.String
	return nil
}
func (s *fakeStore) FailGenerationTask(_ context.Context, arg sqlcdb.FailGenerationTaskParams) error {
	s.failed = true
	s.failErr = arg.Error.String
	return nil
}
func (s *fakeStore) InsertGeneratedProblem(_ context.Context, arg sqlcdb.InsertGeneratedProblemParams) (sqlcdb.InsertGeneratedProblemRow, error) {
	s.problems = append(s.problems, arg)
	return sqlcdb.InsertGeneratedProblemRow{}, nil
}
func (s *fakeStore) ListSimhashesForMistake(context.Context, pgtype.UUID) ([]pgtype.Int8, error) {
	return s.simhashes, nil
}
func (s *fakeStore) FindSimilarProblem(context.Context, sqlcdb.FindSimilarProblemParams) (sqlcdb.FindSimilarProblemRow, error) {
	if s.similar != nil {
		return *s.similar, nil
	}
	return sqlcdb.FindSimilarProblemRow{}, pgx.ErrNoRows
}

type fakeMistakes struct {
	content   []byte
	kpIDs     []int64
	subjectID int16
}

func (f fakeMistakes) GetContent(context.Context, uuid.UUID, uuid.UUID) (int16, []int64, []byte, error) {
	if f.subjectID == 0 {
		f.subjectID = 1
	}
	return f.subjectID, f.kpIDs, f.content, nil
}

type fakeKpPath struct {
	path string
	err  error
}

func (f fakeKpPath) GetPath(context.Context, uuid.UUID, int64) (string, error) {
	return f.path, f.err
}

// ---- helpers ----

type fakeSubjects struct {
	name string
	err  error
}

func (f fakeSubjects) GetSubjectProfile(_ context.Context, _ uuid.UUID, id int16) (subjectprofile.Profile, error) {
	if f.err != nil {
		return subjectprofile.Profile{}, f.err
	}
	name := f.name
	if name == "" {
		name = "数学"
	}
	return subjectprofile.Default().Resolve(id, name), nil
}

func newTestPipeline(store Store, llm LLMClient, mistakes MistakeLoader, kp KpPathfinder) *Pipeline {
	return New(store, llm, mistakes, kp).WithSubjectProvider(fakeSubjects{})
}

func newTask(retryCount int) sqlcdb.GenerationTask {
	return sqlcdb.GenerationTask{
		ID:         uuid.New(),
		UserID:     uuid.New(),
		MistakeID:  uuid.New(),
		GenType:    "VARIANT",
		Count:      2,
		TemplateID: pgtype.Text{String: "math_variant", Valid: true},
		Status:     sqlcdb.GenTaskStatusGENERATING,
		RetryCount: int32(retryCount),
		CreatedAt:  time.Now(),
	}
}

func genResponse(vs ...prompts.Variant) string {
	payload, _ := json.Marshal(map[string]any{"variants": vs})
	return string(payload)
}

var testTemplate = sqlcdb.PromptTemplate{
	Content: "知识点：{{.KpPath}}\n数量：{{.N}}\n原题：{{.Stem}}\n解答：{{.Solution}}",
}

var testMistake = fakeMistakes{content: []byte(`{"stem_text":"解方程 x²-5x+6=0","answer":"x=2 或 x=3","analysis":"因式分解"}`)}

// ---- tests ----

func TestPipelineHappyPath(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "因式分解 (x-3)(x-4)"}
	v2 := prompts.Variant{Stem: "解方程 x²-8x+15=0", Answer: "x=3 或 x=5", Solution: "因式分解 (x-3)(x-5)"}

	llm := &fakeLLM{
		genResponse: genResponse(v1, v2),
		verifyAnswers: map[string]string{
			v1.Stem: "答案：x=3 或 x=4", // 带前缀也判一致（归一化）
			v2.Stem: "x=3 或 x=5",
		},
	}
	store := &fakeStore{template: testTemplate}
	p := newTestPipeline(store, llm, testMistake, nil)

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatalf("ProcessTask: %v", err)
	}
	if !store.done || store.failed || store.retried {
		t.Fatalf("task 应 DONE: done=%v retried=%v failed=%v (%s)", store.done, store.retried, store.failed, store.failErr)
	}
	if len(store.problems) != 2 {
		t.Fatalf("应入库 2 题, got %d", len(store.problems))
	}
	// 交叉验证硬约束：verify 的 exclude_provider 必须是生成方
	if llm.lastExclude != "deepseek" {
		t.Errorf("verify 未排除生成方, exclude=%q", llm.lastExclude)
	}
	// 验证通过的题 confidence=0.9 / CROSS_MODEL
	for _, pb := range store.problems {
		if pb.VerifyMethod.String != "CROSS_MODEL" || pb.ConfidenceScore.Float32 != 0.9 {
			t.Errorf("题目标记错误: %+v", pb)
		}
	}
}

func TestPipelineVerifyMismatchDropped(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "…"}
	v2 := prompts.Variant{Stem: "解方程 x²-8x+15=0", Answer: "x=3 或 x=5", Solution: "…"}
	llm := &fakeLLM{
		genResponse: genResponse(v1, v2),
		verifyAnswers: map[string]string{
			v1.Stem: "x=1 或 x=12", // 验证模型给出不同答案
			v2.Stem: "x=3 或 x=5",
		},
		arbAnswers: map[string]string{
			v1.Stem: "x=1 或 x=12", // 仲裁站在验证方 → 生成方答案被否决，丢弃
		},
	}
	store := &fakeStore{template: testTemplate}
	p := newTestPipeline(store, llm, testMistake, nil)

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatalf("ProcessTask: %v", err)
	}
	if len(store.problems) != 1 {
		t.Fatalf("仲裁否决的题应丢弃, got %d 题入库", len(store.problems))
	}
	if !store.done {
		t.Fatal("有 1 题通过即应 DONE")
	}
}

func TestPipelineArbitrationRescues(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "…"}
	llm := &fakeLLM{
		genResponse:   genResponse(v1),
		verifyAnswers: map[string]string{v1.Stem: "x=1 或 x=12"}, // 验证方不一致
		arbAnswers:    map[string]string{v1.Stem: "x=3 或 x=4"},  // 仲裁与生成方一致 → 保留
	}
	store := &fakeStore{template: testTemplate}
	p := newTestPipeline(store, llm, testMistake, nil)

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if len(store.problems) != 1 {
		t.Fatalf("仲裁通过的题应保留, got %d", len(store.problems))
	}
	pb := store.problems[0]
	if pb.VerifyMethod.String != "ARBITRATED" || pb.ConfidenceScore.Float32 != 0.75 {
		t.Errorf("仲裁题标记错误: method=%q confidence=%v", pb.VerifyMethod.String, pb.ConfidenceScore.Float32)
	}
}

func TestPipelineKpPathInPrompt(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "…"}
	llm := &fakeLLM{
		genResponse:   genResponse(v1),
		verifyAnswers: map[string]string{v1.Stem: "x=3 或 x=4"},
	}
	store := &fakeStore{template: testTemplate}
	mistakes := fakeMistakes{content: testMistake.content, kpIDs: []int64{42}}
	p := newTestPipeline(store, llm, mistakes, fakeKpPath{path: "初中数学 / 九年级 / 一元二次方程"})

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if !contains(llm.lastGenUser, "一元二次方程") {
		t.Errorf("生成 prompt 缺少知识点路径: %s", llm.lastGenUser)
	}

	// 路径查询失败：降级留空，不阻断生成
	store2 := &fakeStore{template: testTemplate}
	p2 := newTestPipeline(store2, llm, mistakes, fakeKpPath{err: fmt.Errorf("knowledge-svc down")})
	if err := p2.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if !store2.done {
		t.Error("kp 路径故障不应阻断生成")
	}
}

func TestPipelineAllRejectedRetries(t *testing.T) {
	v1 := prompts.Variant{Stem: "s", Answer: "A", Solution: "sol"}
	llm := &fakeLLM{genResponse: genResponse(v1), verifyErr: fmt.Errorf("provider down")}
	store := &fakeStore{template: testTemplate}
	p := newTestPipeline(store, llm, testMistake, nil)

	// retry_count=0 → 回队
	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if !store.retried || store.failed {
		t.Fatalf("首次失败应回队重试: retried=%v failed=%v", store.retried, store.failed)
	}
	// retry_count=2 → 失败终止
	store2 := &fakeStore{template: testTemplate}
	p2 := newTestPipeline(store2, llm, testMistake, nil)
	if err := p2.ProcessTask(context.Background(), newTask(2)); err != nil {
		t.Fatal(err)
	}
	if !store2.failed {
		t.Fatal("重试耗尽应 FAILED")
	}
}

func TestPipelineDedup(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "…"}
	// 预置一个与 v1 完全相同的题干哈希 → 近似重复被拦截
	dupHash := int64(dedup.SimHash64(v1.Stem))
	llm := &fakeLLM{
		genResponse:   genResponse(v1),
		verifyAnswers: map[string]string{v1.Stem: "x=3 或 x=4"},
	}
	store := &fakeStore{
		template:  testTemplate,
		simhashes: []pgtype.Int8{{Int64: dupHash, Valid: true}},
	}
	p := newTestPipeline(store, llm, testMistake, nil)

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if len(store.problems) != 0 {
		t.Fatal("近似重复题应被拦截")
	}
	if !store.retried {
		t.Fatal("全部被拦截应回队重试")
	}
}

func TestPipelineGenerateError(t *testing.T) {
	llm := &fakeLLM{genErr: fmt.Errorf("rate limited")}
	store := &fakeStore{template: testTemplate}
	p := newTestPipeline(store, llm, testMistake, nil)

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if !store.retried {
		t.Fatal("生成失败应回队")
	}
}

// ---- 语义去重（§9.3 第④层增强） ----

type fakeEmbedder struct {
	vec []float32
	err error
}

func (f *fakeEmbedder) Embed(context.Context, string) ([]float32, error) {
	if f.err != nil {
		return nil, f.err
	}
	return f.vec, nil
}

func embedOK() *fakeEmbedder { return &fakeEmbedder{vec: []float32{0.1, 0.2, 0.3}} }

func TestPipelineSemanticDupDropped(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "…"}
	llm := &fakeLLM{
		genResponse:   genResponse(v1),
		verifyAnswers: map[string]string{v1.Stem: "x=3 或 x=4"},
	}
	store := &fakeStore{
		template: testTemplate,
		// 同错题已有题目的最近邻相似度超阈值（> 0.92）→ 判重复丢弃
		similar: &sqlcdb.FindSimilarProblemRow{ID: uuid.New(), Similarity: 0.97},
	}
	p := newTestPipeline(store, llm, testMistake, nil).WithEmbedder(embedOK(), 0)

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if len(store.problems) != 0 {
		t.Fatal("语义重复题应被拦截（且不再消耗交叉验证调用）")
	}
	if !store.retried {
		t.Fatal("全部被拦截应回队重试")
	}
}

func TestPipelineSemanticDedupKeepsAndStoresEmbedding(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "…"}
	llm := &fakeLLM{
		genResponse:   genResponse(v1),
		verifyAnswers: map[string]string{v1.Stem: "x=3 或 x=4"},
	}
	// 最近邻相似度低于阈值 → 保留，且 embedding 随题入库
	store := &fakeStore{
		template: testTemplate,
		similar:  &sqlcdb.FindSimilarProblemRow{ID: uuid.New(), Similarity: 0.50},
	}
	p := newTestPipeline(store, llm, testMistake, nil).WithEmbedder(embedOK(), 0)

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if len(store.problems) != 1 {
		t.Fatalf("低于阈值的题应保留, got %d 题入库", len(store.problems))
	}
	got := store.problems[0].Embedding
	if got == nil || got.Slice()[0] != 0.1 {
		t.Fatalf("embedding 应随题入库: %+v", got)
	}
}

func TestPipelineEmbedFailureDegrades(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "…"}
	llm := &fakeLLM{
		genResponse:   genResponse(v1),
		verifyAnswers: map[string]string{v1.Stem: "x=3 或 x=4"},
	}
	store := &fakeStore{template: testTemplate}
	p := newTestPipeline(store, llm, testMistake, nil).
		WithEmbedder(&fakeEmbedder{err: fmt.Errorf("llm-gateway embed down")}, 0)

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	// 降级语义：EMBED 故障不阻塞生成，embedding 存 NULL，仅靠 SimHash
	if len(store.problems) != 1 {
		t.Fatalf("EMBED 故障应降级放行, got %d 题入库", len(store.problems))
	}
	if store.problems[0].Embedding != nil {
		t.Fatal("降级路径 embedding 应为 nil（落库 NULL）")
	}
	if !store.done {
		t.Fatal("降级路径任务应 DONE")
	}
}

// embedder 未配置（nil）：语义层整体关闭，行为与接入前一致。
func TestPipelineNoEmbedderKeepsLegacyBehavior(t *testing.T) {
	v1 := prompts.Variant{Stem: "解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "…"}
	llm := &fakeLLM{
		genResponse:   genResponse(v1),
		verifyAnswers: map[string]string{v1.Stem: "x=3 或 x=4"},
	}
	store := &fakeStore{template: testTemplate}
	p := newTestPipeline(store, llm, testMistake, nil) // 不接 embedder

	if err := p.ProcessTask(context.Background(), newTask(0)); err != nil {
		t.Fatal(err)
	}
	if len(store.problems) != 1 || store.problems[0].Embedding != nil {
		t.Fatalf("无 embedder 时应仅 SimHash 去重、embedding 存 NULL: %+v", store.problems)
	}
}
