package config

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

Mailer_Config :: struct {
	cloudflare_account_id: string,
	cloudflare_api_token:  string,
	from:                  string,
	to_owner:              string,
	twilio_account_sid:    string,
	twilio_api_key_sid:    string,
	twilio_api_key_secret: string,
	twilio_from:           string,
	owner_phone:           string,
}

App_Config :: struct {
	port:   int,
	mailer: Mailer_Config,
}

@(private)
zero_and_delete_string :: proc(s: ^string) {
	if len(s^) > 0 {
		mem.zero(raw_data(s^), len(s^))
		delete(s^)
		s^ = ""
	}
}

@(private)
set_cloned_string :: proc(dst: ^string, value: string) {
	zero_and_delete_string(dst)
	dst^ = len(value) > 0 ? strings.clone(value) : ""
}

@(private)
is_ascii_space :: proc(b: byte) -> bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n' || b == '\v' || b == '\f'
}

@(private)
parse_double_quoted_env_value :: proc(val: string) -> (string, bool) {
	b := strings.builder_make(context.temp_allocator)
	i := 1
	for i < len(val) {
		ch := val[i]
		if ch == '\\' && i + 1 < len(val) {
			next := val[i + 1]
			if next == '"' || next == '\\' {
				strings.write_byte(&b, next)
			} else {
				strings.write_byte(&b, '\\')
				strings.write_byte(&b, next)
			}
			i += 2
			continue
		}
		if ch == '"' {
			after := strings.trim_space(val[i + 1:])
			if len(after) == 0 || after[0] == '#' {
				return strings.to_string(b), true
			}
			return "", false
		}
		strings.write_byte(&b, ch)
		i += 1
	}
	return "", false
}

@(private)
parse_env_value :: proc(raw: string) -> string {
	val := strings.trim_space(raw)
	if len(val) == 0 || val[0] == '#' {
		return ""
	}

	if val[0] == '"' {
		if parsed, ok := parse_double_quoted_env_value(val); ok {
			return parsed
		}
	} else if val[0] == '\'' {
		if rel_idx := strings.index_byte(val[1:], '\''); rel_idx >= 0 {
			close_idx := 1 + rel_idx
			after := strings.trim_space(val[close_idx + 1:])
			if len(after) == 0 || after[0] == '#' {
				return val[1:close_idx]
			}
		}
	}

	for i := 1; i < len(val); i += 1 {
		if val[i] == '#' && is_ascii_space(val[i - 1]) {
			val = strings.trim_space(val[:i])
			break
		}
	}
	return val
}

@(private)
apply_key_value :: proc(app_config: ^App_Config, key, value: string) {
	switch key {
	case "PORT":
		trimmed_port := strings.trim_space(value)
		if port, ok := strconv.parse_int(trimmed_port); ok && 1 <= port && port <= 65535 {
			app_config.port = port
		} else {
			log.warnf("config: invalid PORT %q (expected 1..65535); keeping %d", value, app_config.port)
		}
	case "CLOUDFLARE_ACCOUNT_ID":
		set_cloned_string(&app_config.mailer.cloudflare_account_id, value)
	case "CLOUDFLARE_API_TOKEN":
		set_cloned_string(&app_config.mailer.cloudflare_api_token, value)
	case "TWILIO_ACCOUNT_SID":
		set_cloned_string(&app_config.mailer.twilio_account_sid, value)
	case "TWILIO_API_KEY_SID":
		set_cloned_string(&app_config.mailer.twilio_api_key_sid, value)
	case "TWILIO_API_KEY_SECRET":
		set_cloned_string(&app_config.mailer.twilio_api_key_secret, value)
	case "TWILIO_FROM":
		set_cloned_string(&app_config.mailer.twilio_from, value)
	case "MAILER_FROM":
		set_cloned_string(&app_config.mailer.from, value)
	case "TO_OWNER":
		set_cloned_string(&app_config.mailer.to_owner, value)
	case "OWNER_PHONE":
		set_cloned_string(&app_config.mailer.owner_phone, value)
	}
}

destroy :: proc(cfg: ^App_Config) {
	if cfg == nil {
		return
	}
	fields := [?]^string{
		&cfg.mailer.cloudflare_account_id,
		&cfg.mailer.cloudflare_api_token,
		&cfg.mailer.from,
		&cfg.mailer.to_owner,
		&cfg.mailer.twilio_account_sid,
		&cfg.mailer.twilio_api_key_sid,
		&cfg.mailer.twilio_api_key_secret,
		&cfg.mailer.twilio_from,
		&cfg.mailer.owner_phone,
	}
	for field in fields {
		zero_and_delete_string(field)
	}
}

load :: proc(path := ".env") -> App_Config {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	app_config := App_Config{
		port = 8080,
	}

	if data, err := os.read_entire_file(path, context.allocator); err == nil {
		defer delete(data)
		content := strings.trim_prefix(string(data), "\xef\xbb\xbf")
		lines := strings.split_lines(content, context.temp_allocator)
		for line in lines {
			trimmed := strings.trim_space(line)
			if len(trimmed) == 0 || strings.has_prefix(trimmed, "#") {
				continue
			}
			if strings.has_prefix(trimmed, "export") && len(trimmed) > len("export") && is_ascii_space(trimmed[len("export")]) {
				trimmed = strings.trim_space(trimmed[len("export"):])
			}
			equals_index := strings.index_byte(trimmed, '=')
			if equals_index <= 0 {
				continue
			}
			key := strings.trim_space(trimmed[:equals_index])
			value := parse_env_value(trimmed[equals_index + 1:])
			apply_key_value(&app_config, key, value)
		}
	} else if err != .Not_Exist {
		fmt.eprintfln("config: warning: failed to read %q: %v", path, err)
	}

	env_keys := [?]string{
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
	for key in env_keys {
		if value, ok := os.lookup_env(key, context.temp_allocator); ok {
			apply_key_value(&app_config, key, value)
		}
	}

	return app_config
}
