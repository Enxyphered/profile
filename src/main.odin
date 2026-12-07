package main

import "core:fmt"
import "core:log"
import "core:os"
import http "../lib/odnet/odnetlib"
import contact "features/contact"
import profile "features/profile"
import config "shared/config"
import mailer "shared/mailer"
import security "shared/security"

main :: proc() {
	context.logger = log.create_console_logger()
	defer log.destroy_console_logger(context.logger)

	app_config := config.load()
	mailer.init(app_config.mailer)
	if !mailer.global_init() {
		log.error("Failed to initialize mailer curl backend; contact emails may fail to send")
	}

	server_config := http.DEFAULT_CONFIG
	server_config.port = app_config.port
	server_config.num_workers = 1
	server_config.max_connections = 64
	server_config.send_buffer_size = 64 * 1024
	server_config.cork_buffer_size = 64 * 1024
	server_config.request_arena_size = 256 * 1024
	server_config.keep_alive_secs = 150

	server: http.Server
	http.server_init(&server, server_config)
	defer http.server_destroy(&server)

	profile.register_routes(&server, contact.render_default_contact_slot)
	contact.register_routes(&server)
	http.server_not_found(&server, security.not_found_handler)

	static_options := http.DEFAULT_STATIC_OPTIONS
	static_options.index_file = ""
	static_options.in_memory = true
	static_options.max_ram_file_size = 5 * 1024 * 1024
	static_options.max_age_seconds = 10

	if !http.server_static(&server, "/", "static", static_options) {
		fmt.eprintln("Failed to mount static directory")
		os.exit(1)
	}

	fmt.printfln("Server running on http://localhost:%d", server_config.port)
	free_all(context.temp_allocator)
	http.server_start(&server)
}
