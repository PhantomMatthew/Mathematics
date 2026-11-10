package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"gopkg.in/yaml.v3"

	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/content"
)

type bundleFile struct {
	Problems []bundleProblem `yaml:"problems"`
	Papers   []bundlePaper   `yaml:"papers"`
}

type bundleProblem struct {
	ID        string              `yaml:"id"`
	SubjectID int                 `yaml:"subject_id"`
	Problem   content.ProblemBody `yaml:"problem"`
}

type bundlePaper struct {
	ID        string            `yaml:"id"`
	SubjectID int               `yaml:"subject_id"`
	Paper     content.PaperBody `yaml:"paper"`
}

func main() {
	if len(os.Args) < 3 {
		fmt.Fprintln(os.Stderr, "usage: contentctl validate <dir> | contentctl import <dir> --author <uuid> [--update]")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "validate":
		if err := validateDir(os.Args[2]); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	case "import":
		author, update, dir, err := parseImport(os.Args[2:])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(2)
		}
		if err := importDir(dir, author, update); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	default:
		fmt.Fprintln(os.Stderr, "unknown command")
		os.Exit(2)
	}
}

func parseImport(args []string) (uuid.UUID, bool, string, error) {
	if len(args) < 1 {
		return uuid.Nil, false, "", errors.New("import <dir> --author <uuid> [--update]")
	}
	dir := args[0]
	var author string
	update := false
	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--update":
			update = true
		case "--author":
			i++
			if i >= len(args) {
				return uuid.Nil, false, "", errors.New("--author required")
			}
			author = args[i]
		default:
			return uuid.Nil, false, "", fmt.Errorf("unknown flag %s", args[i])
		}
	}
	id, err := uuid.Parse(author)
	if err != nil {
		return uuid.Nil, false, "", errors.New("--author must be a uuid")
	}
	return id, update, dir, nil
}

func loadBundle(dir string) (bundleFile, error) {
	raw, err := os.ReadFile(filepath.Join(dir, "bundle.yaml"))
	if err != nil {
		return bundleFile{}, err
	}
	var bundle bundleFile
	if err := yaml.Unmarshal(raw, &bundle); err != nil {
		return bundleFile{}, err
	}
	return bundle, nil
}

func validateDir(dir string) error {
	bundle, err := loadBundle(dir)
	if err != nil {
		return err
	}
	for _, item := range bundle.Problems {
		if _, err := uuid.Parse(item.ID); err != nil {
			return fmt.Errorf("problem %s: id must be a uuid", item.ID)
		}
		if err := content.CheckProblemShape(&item.Problem); err != nil {
			return fmt.Errorf("problem %s: %w", item.ID, err)
		}
		for _, image := range item.Problem.Images {
			if _, err := os.Stat(filepath.Join(dir, image)); err != nil {
				return fmt.Errorf("problem %s: image %s", item.ID, image)
			}
		}
	}
	for _, item := range bundle.Papers {
		if _, err := uuid.Parse(item.ID); err != nil {
			return fmt.Errorf("paper %s: id must be a uuid", item.ID)
		}
		if item.Paper.Title == "" || len(item.Paper.Sections) == 0 {
			return fmt.Errorf("paper %s: title and sections required", item.ID)
		}
	}
	fmt.Println("ok")
	return nil
}

func importDir(dir string, author uuid.UUID, update bool) error {
	bundle, err := loadBundle(dir)
	if err != nil {
		return err
	}
	dsn := os.Getenv("DATABASE_URL")
	if dsn == "" {
		return errors.New("DATABASE_URL required")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		return err
	}
	defer pool.Close()
	store, err := storage.FromEnv()
	if err != nil {
		return err
	}
	tx, err := pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	var exists bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM users WHERE id=$1 AND deleted_at IS NULL)`, author).Scan(&exists); err != nil {
		return err
	}
	if !exists {
		return errors.New("author not found")
	}
	for _, item := range bundle.Problems {
		body := item.Problem
		for i, image := range body.Images {
			key, err := putImage(ctx, store, dir, author, image)
			if err != nil {
				return fmt.Errorf("problem %s: %w", item.ID, err)
			}
			body.Images[i] = key
		}
		if err := content.ValidateProblem(ctx, tx, author, &body); err != nil {
			return fmt.Errorf("problem %s: %w", item.ID, err)
		}
		raw, err := json.Marshal(body)
		if err != nil {
			return err
		}
		if err := upsertContent(ctx, tx, item.ID, author, "problem", item.SubjectID, raw, update); err != nil {
			return fmt.Errorf("problem %s: %w", item.ID, err)
		}
	}
	var blocked []string
	for _, item := range bundle.Papers {
		var missing []string
		for _, section := range item.Paper.Sections {
			for _, ref := range section.Items {
				var state string
				err := tx.QueryRow(ctx, `SELECT r.status FROM knowledge_content_documents d
					JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=$2
					WHERE d.id=$1 AND d.kind='problem'`, ref.ContentID, ref.Revision).Scan(&state)
				if err != nil || state != "published" {
					missing = append(missing, ref.ContentID)
				}
			}
		}
		if len(missing) > 0 {
			blocked = append(blocked, missing...)
			continue
		}
		if err := content.ValidatePaper(ctx, tx, int16(item.SubjectID), &item.Paper, true); err != nil {
			return fmt.Errorf("paper %s: %w", item.ID, err)
		}
		raw, err := json.Marshal(item.Paper)
		if err != nil {
			return err
		}
		if err := upsertContent(ctx, tx, item.ID, author, "paper", item.SubjectID, raw, update); err != nil {
			return fmt.Errorf("paper %s: %w", item.ID, err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return err
	}
	if len(blocked) > 0 {
		for _, id := range blocked {
			fmt.Println(id)
		}
		return errors.New("paper references unpublished problems")
	}
	fmt.Println("imported")
	return nil
}

func upsertContent(ctx context.Context, tx pgx.Tx, id string, author uuid.UUID, kind string, subject int, payload []byte, update bool) error {
	if _, err := uuid.Parse(id); err != nil || subject < 1 || subject > 32767 {
		return errors.New("invalid id or subject_id")
	}
	var storedAuthor *string
	var storedKind string
	var stored []byte
	var revision int
	err := tx.QueryRow(ctx, `SELECT d.author_id::text, d.kind, d.current_revision, r.payload
		FROM knowledge_content_documents d
		JOIN knowledge_content_revisions r ON r.content_id=d.id AND r.revision=d.current_revision
		WHERE d.id=$1 FOR UPDATE OF d`, id).Scan(&storedAuthor, &storedKind, &revision, &stored)
	if err == nil {
		if storedAuthor == nil || *storedAuthor != author.String() || storedKind != kind {
			return errors.New("content id belongs to different author or kind")
		}
		if bytesEqual(stored, payload) {
			return nil
		}
		if !update {
			return errors.New("content differs; pass --update")
		}
		if revision >= 100 {
			return errors.New("content revision limit reached")
		}
		revision++
		if _, err := tx.Exec(ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload) VALUES($1,$2,'in_review',$3)`, id, revision, payload); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE knowledge_content_documents SET current_revision=$2,updated_at=clock_timestamp() WHERE id=$1`, id, revision); err != nil {
			return err
		}
		_, err = tx.Exec(ctx, `INSERT INTO knowledge_content_events(content_id,revision,actor_id,action,note) VALUES($1,$2,$3,'submit','operator_import')`, id, revision, author)
		return err
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO knowledge_content_documents(id, author_id, current_revision, kind, subject_id, origin)
		VALUES($1,$2,1,$3,$4,'operator_import')`, id, author, kind, subject); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload) VALUES($1,1,'in_review',$2)`, id, payload); err != nil {
		return err
	}
	_, err = tx.Exec(ctx, `INSERT INTO knowledge_content_events(content_id,revision,actor_id,action,note) VALUES($1,1,$2,'submit','operator_import')`, id, author)
	return err
}

func bytesEqual(stored, payload []byte) bool {
	var left, right any
	if json.Unmarshal(stored, &left) != nil || json.Unmarshal(payload, &right) != nil {
		return string(stored) == string(payload)
	}
	a, _ := json.Marshal(left)
	b, _ := json.Marshal(right)
	return string(a) == string(b)
}

func putImage(ctx context.Context, store *storage.S3, dir string, author uuid.UUID, rel string) (string, error) {
	if strings.Contains(rel, "..") || filepath.IsAbs(rel) {
		return "", errors.New("image path must stay inside the bundle")
	}
	data, err := os.ReadFile(filepath.Join(dir, rel))
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(data)
	ext := strings.ToLower(filepath.Ext(rel))
	key := "content/" + author.String() + "/" + hex.EncodeToString(sum[:]) + ext
	if store != nil {
		if err := store.Put(ctx, key, strings.NewReader(string(data)), int64(len(data)), "application/octet-stream"); err != nil {
			return "", err
		}
		return key, nil
	}
	root := os.Getenv("GATEWAY_UPLOAD_DIR")
	if root == "" {
		root = "./data/uploads"
	}
	full := filepath.Join(root, filepath.FromSlash(key))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		return "", err
	}
	if err := os.WriteFile(full, data, 0o644); err != nil {
		return "", err
	}
	return key, nil
}
