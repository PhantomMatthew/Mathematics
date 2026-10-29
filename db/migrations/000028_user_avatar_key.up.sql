-- 000028: 头像改为对象存储 key（avatars/<user_id>/<uuid>.<ext>）；avatar_url 仅保留为遗留只读值。
ALTER TABLE users ADD COLUMN avatar_key TEXT;
