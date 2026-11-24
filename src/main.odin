package main

import "core:fmt"
import "core:strings"
import http "../lib/odnet/odnetlib"

main :: proc() {
	cfg := http.DEFAULT_CONFIG
	cfg.port = 8080

	server: http.Server
	http.server_init(&server, cfg)

	http.server_get(&server, "/", handle_index)
	
	static_opts := http.DEFAULT_STATIC_OPTIONS
	static_opts.index_file = ""
	static_opts.in_memory = true
	static_opts.max_age_seconds = 10

	http.server_static(&server, "/", "static", static_opts)
	
	fmt.println("Server running on http://localhost:8080")
	http.server_start(&server)
}

handle_index :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	render_home(&b)
	http.response_set_html(res, strings.to_string(b))
}