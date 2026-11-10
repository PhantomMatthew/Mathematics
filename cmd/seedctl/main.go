// seedctl：知识体系种子数据工具（SEED_FORMAT.md）。
// 子命令：validate（CI 强制）/ diff（只读预览）/ apply（幂等导入，--prune 才删库中多余数据）。
// diff/apply 数据库连接走 DATABASE_URL 环境变量。
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/cmd/seedctl/internal/seed"
)

const defaultDatabaseURL = "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable"

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: seedctl <validate|coverage|diff|apply> [seed-dir] [--prune] [--create-subject]")
		os.Exit(2)
	}
	// 标志与位置参数分离：seedctl apply <dir> --prune --create-subject
	prune := false
	createSubject := false
	var positional []string
	for _, a := range os.Args[2:] {
		if a == "--prune" {
			prune = true
			continue
		}
		if a == "--create-subject" {
			createSubject = true
			continue
		}
		positional = append(positional, a)
	}
	dir := "./seed"
	if len(positional) > 0 {
		dir = positional[0]
	}

	switch os.Args[1] {
	case "coverage":
		ds, err := seed.Load(dir)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(2)
		}
		report := seed.ReportCoverage(ds)
		encoder := json.NewEncoder(os.Stdout)
		encoder.SetIndent("", "  ")
		if err := encoder.Encode(report); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(2)
		}
		if len(report.Errors) != 0 {
			os.Exit(1)
		}
	case "validate":
		result, err := seed.Validate(dir)
		if err != nil {
			fmt.Fprintf(os.Stderr, "load seed: %v\n", err)
			os.Exit(2)
		}
		for _, w := range result.Warnings {
			fmt.Printf("WARN  %s\n", w)
		}
		if len(result.Errors) > 0 {
			for _, e := range result.Errors {
				fmt.Printf("ERROR %s\n", e)
			}
			os.Exit(1)
		}
		fmt.Printf("OK: %d points, %d edges, %d curricula, %d mappings, %d tracks, %d tags, %d warnings\n",
			result.PointCount, result.EdgeCount, result.CurriculumCount, result.MappingCount,
			result.TrackCount, result.TagCount, len(result.Warnings))
	case "diff", "apply":
		// 种子先过 §6 校验：脏数据不做 diff（结果不可信），更不导入
		result, err := seed.Validate(dir)
		if err != nil {
			fmt.Fprintf(os.Stderr, "load seed: %v\n", err)
			os.Exit(2)
		}
		if len(result.Errors) > 0 {
			for _, e := range result.Errors {
				fmt.Printf("ERROR %s\n", e)
			}
			os.Exit(1)
		}
		ds, err := seed.Load(dir)
		if err != nil {
			fmt.Fprintf(os.Stderr, "load seed: %v\n", err)
			os.Exit(2)
		}

		dsn := os.Getenv("DATABASE_URL")
		if dsn == "" {
			dsn = defaultDatabaseURL
		}
		ctx := context.Background()
		pool, err := pgxpool.New(ctx, dsn)
		if err != nil {
			fmt.Fprintf(os.Stderr, "connect postgres: %v\n", err)
			os.Exit(2)
		}
		defer pool.Close()

		if os.Args[1] == "diff" {
			d, err := seed.Diff(ctx, pool, ds, createSubject)
			if err != nil {
				fmt.Fprintf(os.Stderr, "diff: %v\n", err)
				os.Exit(2)
			}
			fmt.Print(d.Report())
			return
		}

		sum, err := seed.Apply(ctx, pool, ds, prune, createSubject)
		if err != nil {
			fmt.Fprintf(os.Stderr, "apply（已回滚）: %v\n", err)
			os.Exit(1)
		}
		fmt.Printf("知识点：新增 %d、更新 %d、删除 %d、跳过 %d\n",
			sum.PointsAdded, sum.PointsUpdated, sum.PointsDeleted, sum.PointsSkipped)
		fmt.Printf("边：新增 %d、更新 %d、删除 %d、跳过 %d\n",
			sum.EdgesAdded, sum.EdgesUpdated, sum.EdgesDeleted, sum.EdgesSkipped)
		fmt.Printf("教材版本：新增 %d、更新 %d\n", sum.CurriculaAdded, sum.CurriculaUpdated)
		fmt.Printf("跨版本映射：新增 %d、更新 %d、删除 %d、跳过 %d\n",
			sum.MappingsAdded, sum.MappingsUpdated, sum.MappingsDeleted, sum.MappingsSkipped)
		fmt.Printf("竞赛轨道：新增 %d、更新 %d\n", sum.TracksAdded, sum.TracksUpdated)
		fmt.Printf("竞赛标签：新增 %d、更新 %d、弃用 %d、跳过 %d（不推进 catalog 版本）\n",
			sum.TagsAdded, sum.TagsUpdated, sum.TagsDeprecated, sum.TagsSkipped)
		if sum.VersionBumped {
			fmt.Printf("catalog 版本推进到 %d（客户端 catalog 域将重同步）\n", sum.Version)
			fmt.Printf("catalog 变更日志 %d 条（增量 diff 下发；裁剪 %d 条，保留最近 %d 个版本）\n",
				sum.ChangesLogged, sum.LogPruned, seed.CatalogLogKeepVersions())
		} else {
			fmt.Printf("无变更，catalog 版本保持 %d\n", sum.Version)
		}
	default:
		fmt.Fprintf(os.Stderr, "unknown subcommand %q\n", os.Args[1])
		os.Exit(2)
	}
}
