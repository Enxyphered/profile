package main

import "core:fmt"
import "core:os"
import http "../lib/odnet/odnetlib"
import contact "features/contact"
import profile "features/profile"
import config "shared/config"
import mailer "shared/mailer"

main :: proc() {
	app_config := config.load()
	mailer.init(app_config.mailer)
	_ = mailer.global_init()

	server_config := http.DEFAULT_CONFIG
	server_config.port = app_config.port
	server_config.max_connections = 64
	server_config.recv_buffer_size = 32768
	server_config.send_buffer_size = 524288

	server: http.Server
	http.server_init(&server, server_config)

	profile.register_routes(&server, contact.render_default_contact_slot)
	contact.register_routes(&server)

	static_options := http.DEFAULT_STATIC_OPTIONS
	static_options.index_file = ""
	static_options.in_memory = true
	static_options.max_age_seconds = 10

	if !http.server_static(&server, "/", "static", static_options) {
		fmt.eprintln("Failed to mount static directory")
		os.exit(1)
	}

	fmt.printfln("Server running on http://localhost:%d", server_config.port)
	free_all(context.temp_allocator)
	http.server_start(&server)
}
