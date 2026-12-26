DROP TRIGGER IF EXISTS mnemonic_recall_consent ON learning_analytics_preferences;
DROP FUNCTION IF EXISTS erase_optional_mnemonic_recalls();
DROP TABLE IF EXISTS learning_mnemonic_recalls;
ALTER TABLE learning_analytics_preferences DROP COLUMN mnemonic_recall_policy_version;
