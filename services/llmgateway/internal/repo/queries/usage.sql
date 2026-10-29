-- name: InsertUsageLog :exec
-- 计量落库（metering 批量事务写入）
INSERT INTO llm_usage_logs (user_id, task_type, provider, model,
                            prompt_tokens, output_tokens, cost_micro_usd, latency_ms, success)
VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9);

-- name: CountUserSuccessfulCallsToday :one
-- 配额检查：当日（服务器本地日界）成功调用次数
SELECT count(*) FROM llm_usage_logs
WHERE user_id = $1 AND success AND created_at >= date_trunc('day', now());

-- name: UsageStatsByProvider :many
SELECT provider AS key,
       count(*)::bigint                              AS calls,
       coalesce(sum(prompt_tokens), 0)::bigint       AS prompt_tokens,
       coalesce(sum(output_tokens), 0)::bigint       AS output_tokens,
       coalesce(sum(cost_micro_usd), 0)::bigint      AS cost_micro_usd,
       avg(CASE WHEN success THEN 1.0 ELSE 0.0 END)::float8 AS success_rate
FROM llm_usage_logs
WHERE created_at >= $1 AND created_at < $2
GROUP BY provider
ORDER BY calls DESC;

-- name: UsageStatsByModel :many
SELECT (provider || '/' || model)::text             AS key,
       count(*)::bigint                              AS calls,
       coalesce(sum(prompt_tokens), 0)::bigint       AS prompt_tokens,
       coalesce(sum(output_tokens), 0)::bigint       AS output_tokens,
       coalesce(sum(cost_micro_usd), 0)::bigint      AS cost_micro_usd,
       avg(CASE WHEN success THEN 1.0 ELSE 0.0 END)::float8 AS success_rate
FROM llm_usage_logs
WHERE created_at >= $1 AND created_at < $2
GROUP BY provider, model
ORDER BY calls DESC;

-- name: UsageStatsByTaskType :many
SELECT task_type AS key,
       count(*)::bigint                              AS calls,
       coalesce(sum(prompt_tokens), 0)::bigint       AS prompt_tokens,
       coalesce(sum(output_tokens), 0)::bigint       AS output_tokens,
       coalesce(sum(cost_micro_usd), 0)::bigint      AS cost_micro_usd,
       avg(CASE WHEN success THEN 1.0 ELSE 0.0 END)::float8 AS success_rate
FROM llm_usage_logs
WHERE created_at >= $1 AND created_at < $2
GROUP BY task_type
ORDER BY calls DESC;
