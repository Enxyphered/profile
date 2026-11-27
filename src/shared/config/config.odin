package config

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
apply_key_value :: proc(app_config: ^App_Config, key, value: string) {
	switch key {
	case "PORT":
		if port, ok := strconv.parse_int(value); ok && port > 0 {
			app_config.port = port
		}
	case "CLOUDFLARE_ACCOUNT_ID":
		app_config.mailer.cloudflare_account_id = strings.clone(value)
	case "CLOUDFLARE_API_TOKEN":
		app_config.mailer.cloudflare_api_token = strings.clone(value)
	case "TWILIO_ACCOUNT_SID":
		app_config.mailer.twilio_account_sid = strings.clone(value)
	case "TWILIO_API_KEY_SID":
		app_config.mailer.twilio_api_key_sid = strings.clone(value)
	case "TWILIO_API_KEY_SECRET":
		app_config.mailer.twilio_api_key_secret = strings.clone(value)
	case "TWILIO_FROM":
		app_config.mailer.twilio_from = strings.clone(value)
	case "MAILER_FROM":
		app_config.mailer.from = strings.clone(value)
	case "TO_OWNER":
		app_config.mailer.to_owner = strings.clone(value)
	case "OWNER_PHONE":
		app_config.mailer.owner_phone = strings.clone(value)
	}
}

load :: proc(path := ".env") -> App_Config {
	app_config := App_Config{
		port = 8080,
	}

	if data, err := os.read_entire_file(path, context.allocator); err == nil {
		defer delete(data)
		lines := strings.split_lines(string(data), context.temp_allocator)
		for line in lines {
			trimmed := strings.trim_space(line)
			if len(trimmed) == 0 || strings.has_prefix(trimmed, "#") {
				continue
			}
			equals_index := strings.index_byte(trimmed, '=')
			if equals_index <= 0 {
				continue
			}
			key := strings.trim_space(trimmed[:equals_index])
			value := strings.trim_space(trimmed[equals_index + 1:])
			apply_key_value(&app_config, key, value)
		}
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
