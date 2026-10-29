package server_test

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
)

func checkGenerationPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	pool, err := pgxpool.New(context.Background(), smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	return pool
}

func checkGenerationSource(t *testing.T, pool *pgxpool.Pool) (uuid.UUID, uuid.UUID) {
	t.Helper()
	ctx := context.Background()
	uid, mistakeID := uuid.New(), uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users(id,phone) VALUES($1,$2)`, uid, "8"+uid.String()[:10]); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects(id,name) VALUES(1,'数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO mistakes(id,user_id,subject_id,content)
		VALUES($1,$2,1,'{"stem_text":"Solve x+1=2","answer":"1"}')`, mistakeID, uid); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		for _, sql := range []string{
			`DELETE FROM practice_attempts WHERE user_id=$1`,
			`DELETE FROM practice_items WHERE set_id IN (SELECT id FROM practice_sets WHERE user_id=$1)`,
			`DELETE FROM generated_problems WHERE user_id=$1`,
			`DELETE FROM practice_sets WHERE user_id=$1`,
			`DELETE FROM generation_tasks WHERE user_id=$1`,
			`DELETE FROM mistakes WHERE user_id=$1`,
			`DELETE FROM users WHERE id=$1`,
			`DELETE FROM outbox_events WHERE payload->>'user_id'=$1::text`,
		} {
			if _, err := pool.Exec(ctx, sql, uid); err != nil {
				t.Error(err)
			}
		}
	})
	return uid, mistakeID
}

func checkGenerationReq(key, mistake uuid.UUID) *practicev1.CreatePracticeSetRequest {
	requestID := key.String()
	return &practicev1.CreatePracticeSetRequest{CheckRequestId: &requestID, Source: practicev1.PracticeSource_MANUAL,
		MistakeIds: []string{mistake.String()}, PerMistake: 1}
}

func checkGenerationAssertCounts(t *testing.T, pool *pgxpool.Pool, uid uuid.UUID, want int) {
	t.Helper()
	var sets, keyed, tasks, events int
	if err := pool.QueryRow(context.Background(), `SELECT
		(SELECT count(*) FROM practice_sets WHERE user_id=$1),
		(SELECT count(*) FROM practice_sets WHERE user_id=$1 AND check_request_id IS NOT NULL AND check_request_payload IS NOT NULL),
		(SELECT count(*) FROM generation_tasks WHERE user_id=$1 AND practice_set_id IS NOT NULL AND count=1 AND gen_type='VARIANT'),
		(SELECT count(*) FROM outbox_events WHERE event_type='generation.requested' AND payload->>'user_id'=$1::text)`,
		uid).Scan(&sets, &keyed, &tasks, &events); err != nil {
		t.Fatal(err)
	}
	if sets != want || keyed != want || tasks != want || events != want {
		t.Fatalf("request/task/outbox not atomic or duplicated: sets=%d keys=%d tasks=%d events=%d want=%d", sets, keyed, tasks, events, want)
	}
}

func TestCheckGenerationRetryAndOwnershipSmoke(t *testing.T) {
	pool := checkGenerationPool(t)
	uid, mistakeID := checkGenerationSource(t, pool)
	foreign, foreignMistake := checkGenerationSource(t, pool)
	s := server.NewPracticeServer(pool, nil, server.WithDailyGenerateLimit(1))
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uid})
	req := checkGenerationReq(uuid.New(), mistakeID)
	type result struct {
		response *practicev1.CreatePracticeSetResponse
		err      error
	}
	results := make(chan result, 6)
	start := make(chan struct{})
	for i := 0; i < cap(results); i++ {
		go func() {
			<-start
			response, err := s.CreatePracticeSet(ctx, req)
			results <- result{response, err}
		}()
	}
	close(start)
	var setID string
	for i := 0; i < cap(results); i++ {
		result := <-results
		if result.err != nil {
			t.Fatal(result.err)
		}
		if setID != "" && setID != result.response.SetId {
			t.Fatal("concurrent retry created another set")
		}
		setID = result.response.SetId
	}
	checkGenerationAssertCounts(t, pool, uid, 1)
	retry, err := s.CreatePracticeSet(ctx, req)
	if err != nil || retry.SetId != setID {
		t.Fatalf("retry was quota-limited: %v %v", retry, err)
	}
	for _, mutate := range []func(*practicev1.CreatePracticeSetRequest){
		func(r *practicev1.CreatePracticeSetRequest) { r.Source = practicev1.PracticeSource_KP },
		func(r *practicev1.CreatePracticeSetRequest) { r.MistakeIds = []string{foreignMistake.String()} },
		func(r *practicev1.CreatePracticeSetRequest) { r.PerMistake = 2 },
		func(r *practicev1.CreatePracticeSetRequest) { r.KpId = 1 },
		func(r *practicev1.CreatePracticeSetRequest) { r.TimeLimitS = proto.Int32(60) },
	} {
		changed := proto.Clone(req).(*practicev1.CreatePracticeSetRequest)
		mutate(changed)
		if _, err := s.CreatePracticeSet(ctx, changed); status.Code(err) != codes.AlreadyExists {
			t.Fatalf("changed key reuse should conflict before quota: %v", err)
		}
	}
	if _, err := s.CreatePracticeSet(ctx, checkGenerationReq(uuid.New(), mistakeID)); status.Code(err) != codes.ResourceExhausted {
		t.Fatalf("new check escaped quota: %v", err)
	}
	if _, err := s.CreatePracticeSet(ctx, checkGenerationReq(uuid.New(), foreignMistake)); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign source accepted: %v", err)
	}
	foreignCtx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: foreign})
	if _, err := s.CreatePracticeSet(foreignCtx, req); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign actor reused key to access set: %v", err)
	}
	foreignReq := proto.Clone(req).(*practicev1.CreatePracticeSetRequest)
	foreignReq.MistakeIds = []string{foreignMistake.String()}
	foreignSet, err := s.CreatePracticeSet(foreignCtx, foreignReq)
	if err != nil || foreignSet.SetId == setID {
		t.Fatalf("request UUID not scoped to owner: %v %v", foreignSet, err)
	}
	for _, mutate := range []func(*practicev1.CreatePracticeSetRequest){
		func(r *practicev1.CreatePracticeSetRequest) { r.CheckRequestId = proto.String("invalid") },
		func(r *practicev1.CreatePracticeSetRequest) { r.CheckRequestId = proto.String(uuid.Nil.String()) },
		func(r *practicev1.CreatePracticeSetRequest) { r.Source = practicev1.PracticeSource_SMART },
		func(r *practicev1.CreatePracticeSetRequest) { r.MistakeIds = append(r.MistakeIds, mistakeID.String()) },
		func(r *practicev1.CreatePracticeSetRequest) { r.PerMistake = 0 },
	} {
		invalid := checkGenerationReq(uuid.New(), mistakeID)
		mutate(invalid)
		if _, err := s.CreatePracticeSet(ctx, invalid); status.Code(err) != codes.InvalidArgument {
			t.Fatalf("invalid check generation accepted: %v", err)
		}
	}
	checkGenerationAssertCounts(t, pool, uid, 1)
}

func TestCheckGenerationRollbackAndQuotaRaceSmoke(t *testing.T) {
	pool := checkGenerationPool(t)
	uid, mistakeID := checkGenerationSource(t, pool)
	s := server.NewPracticeServer(pool, nil, server.WithDailyGenerateLimit(1))
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uid})
	req := checkGenerationReq(uuid.New(), mistakeID)
	name := "check_generation_failure_" + strings.ReplaceAll(uuid.NewString(), "-", "")
	if _, err := pool.Exec(context.Background(), fmt.Sprintf(`CREATE FUNCTION %s() RETURNS trigger AS $$
		BEGIN
			IF NEW.user_id='%s'::uuid THEN
				RAISE EXCEPTION 'test check generation task failure';
			END IF;
			RETURN NEW;
		END $$ LANGUAGE plpgsql;
		CREATE TRIGGER %s BEFORE INSERT ON generation_tasks FOR EACH ROW EXECUTE FUNCTION %s()`, name, uid, name, name)); err != nil {
		t.Fatal(err)
	}
	drop := func() {
		if _, err := pool.Exec(context.Background(), fmt.Sprintf(`DROP TRIGGER IF EXISTS %s ON generation_tasks; DROP FUNCTION IF EXISTS %s()`, name, name)); err != nil {
			t.Error(err)
		}
	}
	t.Cleanup(drop)
	if _, err := s.CreatePracticeSet(ctx, req); status.Code(err) != codes.Internal {
		t.Fatalf("injected generation failure did not fail: %v", err)
	}
	checkGenerationAssertCounts(t, pool, uid, 0)
	drop()
	results := make(chan error, 2)
	for _, request := range []*practicev1.CreatePracticeSetRequest{req, checkGenerationReq(uuid.New(), mistakeID)} {
		go func(req *practicev1.CreatePracticeSetRequest) {
			_, err := s.CreatePracticeSet(ctx, req)
			results <- err
		}(request)
	}
	successes, exhausted := 0, 0
	for i := 0; i < 2; i++ {
		err := <-results
		if err == nil {
			successes++
		} else if status.Code(err) == codes.ResourceExhausted {
			exhausted++
		} else {
			t.Fatal(err)
		}
	}
	if successes != 1 || exhausted != 1 {
		t.Fatalf("different keys raced quota: successes=%d exhausted=%d", successes, exhausted)
	}
	checkGenerationAssertCounts(t, pool, uid, 1)
}

func TestCheckGenerationPracticeExposureSmoke(t *testing.T) {
	pool := checkGenerationPool(t)
	uid, mistakeID := checkGenerationSource(t, pool)
	s := server.NewPracticeServer(pool, nil)
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uid})
	req := checkGenerationReq(uuid.New(), mistakeID)
	created, err := s.CreatePracticeSet(ctx, req)
	if err != nil {
		t.Fatal(err)
	}
	var taskID, problemID uuid.UUID
	if err := pool.QueryRow(context.Background(), `SELECT id FROM generation_tasks WHERE practice_set_id=$1 AND user_id=$2`, created.SetId, uid).Scan(&taskID); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(context.Background(), `INSERT INTO generated_problems(task_id,user_id,mistake_id,content,verify_method,confidence_score,subject_id)
		VALUES($1,$2,$3,'{"stem_text":"Fresh variation","answer":"2","analysis":"Private"}','CROSS_MODEL',0.95,1) RETURNING id`, taskID, uid, mistakeID).Scan(&problemID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(context.Background(), `INSERT INTO practice_items(set_id,problem_id,mistake_id,seq) VALUES($1,$2,$3,1)`, created.SetId, problemID, mistakeID); err != nil {
		t.Fatal(err)
	}
	generating, err := s.GetPracticeSet(ctx, &practicev1.GetPracticeSetRequest{Id: created.SetId})
	if err != nil || generating.Set.Status != practicev1.PracticeSetStatus_GENERATING || len(generating.Items) != 0 {
		t.Fatalf("generating set exposed partial items: %v %v", generating, err)
	}
	var unopened bool
	if err := pool.QueryRow(context.Background(), `SELECT first_opened_at IS NULL FROM practice_sets WHERE id=$1`, created.SetId).Scan(&unopened); err != nil || !unopened {
		t.Fatalf("generating poll marked exposure: %v %v", unopened, err)
	}
	if _, err := pool.Exec(context.Background(), `UPDATE generation_tasks SET status='DONE' WHERE id=$1`, taskID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(context.Background(), `UPDATE practice_sets SET status='READY' WHERE id=$1`, created.SetId); err != nil {
		t.Fatal(err)
	}
	readyRetry, err := s.CreatePracticeSet(ctx, req)
	if err != nil || readyRetry.Status != practicev1.PracticeSetStatus_READY {
		t.Fatalf("keyed retry did not return READY set: %v %v", readyRetry, err)
	}
	if err := pool.QueryRow(context.Background(), `SELECT first_opened_at IS NULL FROM practice_sets WHERE id=$1`, created.SetId).Scan(&unopened); err != nil || !unopened {
		t.Fatal("keyed create retry marked exposure")
	}
	before := time.Now().Add(-time.Second)
	opened, err := s.GetPracticeSet(ctx, &practicev1.GetPracticeSetRequest{Id: created.SetId})
	if err != nil || opened.Set.Status != practicev1.PracticeSetStatus_IN_PROGRESS || len(opened.Items) != 1 {
		t.Fatalf("ready set did not open: %v %v", opened, err)
	}
	if opened.Items[0].Problem.Answer != "" || opened.Items[0].Problem.Analysis != "" {
		t.Fatal("practice open leaked private grading content")
	}
	var first time.Time
	if err := pool.QueryRow(context.Background(), `SELECT first_opened_at FROM practice_sets WHERE id=$1`, created.SetId).Scan(&first); err != nil || first.Before(before) {
		t.Fatalf("first exposure not recorded: %v %v", first, err)
	}
	if _, err := s.GetPracticeSet(ctx, &practicev1.GetPracticeSetRequest{Id: created.SetId}); err != nil {
		t.Fatal(err)
	}
	var second time.Time
	if err := pool.QueryRow(context.Background(), `SELECT first_opened_at FROM practice_sets WHERE id=$1`, created.SetId).Scan(&second); err != nil || !first.Equal(second) {
		t.Fatalf("repeat open changed first exposure: %v %v", second, err)
	}
}
