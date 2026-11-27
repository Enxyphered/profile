package config

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

@(private)
env_test_mu: sync.Mutex

@(test)
test_parse_env_value_unquoted_hash :: proc(t: ^testing.T) {
	testing.expect_value(t, parse_env_value("secret#with#hashes"), "secret#with#hashes")
	testing.expect_value(t, parse_env_value("#leadinghash"), "#leadinghash")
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
	caller_temp := strings.clone("caller-temp-value", context.temp_allocator)
	cfg := load("nonexistent-env-file-for-test.env")
	defer destroy(&cfg)

	testing.expect_value(t, caller_temp, "caller-temp-value")
	testing.expect_value(t, cfg.port, 8080)
}

@(test)
test_load_export_prefix_and_env_file :: proc(t: ^testing.T) {
	sync.guard(&env_test_mu)
	tmp_dir, tmp_err := os.temp_dir(context.temp_allocator)
	testing.expect(t, tmp_err == nil, "expected temp_dir to succeed")
	env_path := strings.concatenate({tmp_dir, "/odnet_config_test.env"}, context.temp_allocator)
	env_content := strings.concatenate({
		"\xef\xbb\xbf",
		"# comment\n",
		"export PORT=9091\n",
		"export\tCLOUDFLARE_API_TOKEN=\"tok\\\"en\\\\1#2\" # inline\n",
		"TWILIO_API_KEY_SECRET=sec#ret123 # comment\n",
		"MAILER_FROM='no-reply@example.com'\n",
	}, context.temp_allocator)

	write_err := os.write_entire_file(env_path, transmute([]byte)env_content)
	testing.expect(t, write_err == nil, "expected temp .env file write to succeed")
	defer os.remove(env_path)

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
	prev_port, had_port := os.lookup_env("PORT", context.temp_allocator)
	os.set_env("PORT", "  7070 \t ")
	defer {
		if had_port {
			os.set_env("PORT", prev_port)
		} else {
			os.unset_env("PORT")
		}
	}

	cfg := load("nonexistent-env-file-for-test.env")
	testing.expect_value(t, cfg.port, 7070)

	set_cloned_string(&cfg.mailer.cloudflare_api_token, "first-secret")
	set_cloned_string(&cfg.mailer.cloudflare_api_token, "second-secret")
	testing.expect_value(t, cfg.mailer.cloudflare_api_token, "second-secret")

	destroy(&cfg)
	testing.expect_value(t, cfg.mailer.cloudflare_api_token, "")
	testing.expect_value(t, cfg.mailer.twilio_api_key_secret, "")
}
