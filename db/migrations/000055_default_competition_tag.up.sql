INSERT INTO tags (id, user_id, name, type, sort_order)
VALUES ('00000000-0000-0000-0000-0000000000a3', NULL, '竞赛', 'CUSTOM', 50)
ON CONFLICT (id) DO NOTHING;
