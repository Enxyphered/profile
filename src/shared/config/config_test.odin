package config

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

@(private)
env_test_mu: sync.Mutex

@(private)
CONFIG_ENV_KEYS :: [?]string{
	"PORT",
	"CLOUDFLARE_ACCOUNT_ID",
	"CLOUDFLARE_API_TOKEN",
	"TWILIO_ACCOUNT_SID",
	"TWILIO_API_KEY_SID",
	"TWILIO_API_KEY_SECRET",
	"TWILIO_FROM",
	"MAILER_FROM",
	"TO_OWNER",
	"OWNER_PHONE",
}

@(private)
Env_Backup :: struct {
	key:   string,
	value: string,
	had:   bool,
}

@(private)
snapshot_and_clear_config_env :: proc() -> [len(CONFIG_ENV_KEYS)]Env_Backup {
	backups: [len(CONFIG_ENV_KEYS)]Env_Backup
	for key, i in CONFIG_ENV_KEYS {
		val, ok := os.lookup_env(key, context.allocator)
		backups[i] = Env_Backup{
			key   = key,
			value = val,
			had   = ok,
		}
		if ok {
			os.unset_env(key)
		}
	}
	return backups
}

@(private)
restore_config_env :: proc(backups: [len(CONFIG_ENV_KEYS)]Env_Backup) {
	for b in backups {
		if b.had {
			os.set_env(b.key, b.value)
			delete(b.value)
		} else {
			os.unset_env(b.key)
		}
	}
}

@(test)
test_parse_env_value_unquoted_hash :: proc(t: ^testing.T) {
	testing.expect_value(t, parse_env_value("secret#with#hashes"), "secret#with#hashes")
	testing.expect_value(t, parse_env_value("#comment"), "")
	testing.expect_value(t, parse_env_value(" # comment"), "")
	testing.expect_value(t, parse_env_value("\t# comment"), "")
	testing.expect_value(t, parse_env_value("value # inline comment"), "value")
	testing.expect_value(t, parse_env_value("value\t# tab comment"), "value")
	testing.expect_value(t, parse_env_value("  spaced#val  # comment"), "spaced#val")
}

@(test)
test_parse_env_value_quotes_and_escapes :: proc(t: ^testing.T) {
	testing.expect_value(t, parse_env_value(`"hello \"world\" \\ path"`), `hello "world" \ path`)
	testing.expect_value(t, parse_env_value(`"escaped\\\"quote" # comment`), `escaped\"quote`)
	testing.expect_value(t, parse_env_value(`"trailing\\" # comment`), `trailing\`)
	testing.expect_value(t, parse_env_value(`"keep\nother"`), `keep\nother`)
	testing.expect_value(t, parse_env_value(`'literal \" \\' # comment`), `literal \" \\`)
	testing.expect_value(t, parse_env_value(`""`), "")
}

@(test)
test_load_preserves_caller_temp_allocations :: proc(t: ^testing.T) {
	sync.guard(&env_test_mu)
	env_backup := snapshot_and_clear_config_env()
	defer restore_config_env(env_backup)

	tmp_dir, tmp_err := os.make_directory_temp("", "odnet_config_missing_*", context.allocator)
	testing.expect(t, tmp_err == nil, "expected make_directory_temp to succeed")
	if tmp_err != nil {
		return
	}
	defer delete(tmp_dir)
	defer os.remove(tmp_dir)

	missing_env_path := strings.concatenate({tmp_dir, "/nonexistent.env"}, context.temp_allocator)
	caller_temp := strings.clone("caller-temp-value", context.temp_allocator)
	cfg := load(missing_env_path)
	defer destroy(&cfg)

	testing.expect_value(t, caller_temp, "caller-temp-value")
	testing.expect_value(t, cfg.port, 8080)
}

@(test)
test_load_export_prefix_and_env_file :: proc(t: ^testing.T) {
	sync.guard(&env_test_mu)
	env_backup := snapshot_and_clear_config_env()
	defer restore_config_env(env_backup)

	env_content := strings.concatenate({
		"\xef\xbb\xbf",
		"# comment\n",
		"export PORT=9091\n",
		"export\tCLOUDFLARE_API_TOKEN=\"tok\\\"en\\\\1#2\" # inline\n",
		"TWILIO_API_KEY_SECRET=sec#ret123 # comment\n",
		"MAILER_FROM='no-reply@example.com'\n",
	}, context.temp_allocator)

	tmp_file, tmp_err := os.create_temp_file("", "odnet_config_test_*.env")
	testing.expect(t, tmp_err == nil, "expected create_temp_file to succeed")
	if tmp_err != nil {
		return
	}
	env_path := strings.clone(os.name(tmp_file), context.temp_allocator)
	_, write_err := os.write_string(tmp_file, env_content)
	close_err := os.close(tmp_file)
	defer os.remove(env_path)
	testing.expect(t, write_err == nil, "expected temp .env file write to succeed")
	testing.expect(t, close_err == nil, "expected temp .env file close to succeed")

	cfg := load(env_path)
	defer destroy(&cfg)

	testing.expect_value(t, cfg.port, 9091)
	testing.expect_value(t, cfg.mailer.cloudflare_api_token, `tok"en\1#2`)
	testing.expect_value(t, cfg.mailer.twilio_api_key_secret, "sec#ret123")
	testing.expect_value(t, cfg.mailer.from, "no-reply@example.com")
}

@(test)
test_load_trims_env_port_and_destroy_clears :: proc(t: ^testing.T) {
	sync.guard(&env_test_mu)
	env_backup := snapshot_and_clear_config_env()
	defer restore_config_env(env_backup)

	tmp_dir, tmp_err := os.make_directory_temp("", "odnet_config_missing_*", context.allocator)
	testing.expect(t, tmp_err == nil, "expected make_directory_temp to succeed")
	if tmp_err != nil {
		return
	}
	defer delete(tmp_dir)
	defer os.remove(tmp_dir)

	missing_env_path := strings.concatenate({tmp_dir, "/nonexistent.env"}, context.temp_allocator)
	os.set_env("PORT", "  7070 \t ")

	cfg := load(missing_env_path)
	testing.expect_value(t, cfg.port, 7070)

	set_cloned_string(&cfg.mailer.cloudflare_api_token, "first-secret")
	set_cloned_string(&cfg.mailer.cloudflare_api_token, "second-secret")
	testing.expect_value(t, cfg.mailer.cloudflare_api_token, "second-secret")

	destroy(&cfg)
	testing.expect_value(t, cfg.mailer.cloudflare_api_token, "")
	testing.expect_value(t, cfg.mailer.twilio_api_key_secret, "")
}
