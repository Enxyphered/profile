package profile

import "core:fmt"
import "core:strings"
import http "../../../lib/odnet/odnetlib"
import security "../../shared/security"
import ui "../../shared/ui"

@(private)
contact_slot_proc: ui.Slot_Proc

register_routes :: proc(s: ^http.Server, contact_slot: ui.Slot_Proc = nil) {
	contact_slot_proc = contact_slot
	http.server_get(s, "/", handle_profile)
	register_meta_file_aliases(s)
}

@(private)
render_profile_body :: proc(b: ^strings.Builder, user_data: rawptr = nil) {
	render_profile_page(b, contact_slot_proc, nil)
}

@(private)
build_absolute_url :: proc(req: ^http.Request, path: string) -> string {
	host, has_host := http.get_header(req, "Host")
	host = strings.trim_space(host)
	if !has_host || len(host) == 0 {
		return path
	}

	proto := "https"
	if raw_proto, has_proto := http.get_header(req, "X-Forwarded-Proto"); has_proto {
		first_proto := raw_proto
		if comma := strings.index_byte(raw_proto, ','); comma >= 0 {
			first_proto = raw_proto[:comma]
		}
		trimmed := strings.to_lower(strings.trim_space(first_proto), context.temp_allocator)
		if trimmed == "http" || trimmed == "https" {
			proto = trimmed
		}
	} else if strings.has_prefix(host, "localhost") || strings.has_prefix(host, "127.0.0.1") {
		proto = "http"
	}

	return fmt.tprintf("%s://%s%s", proto, host, path)
}

handle_profile :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)

	canonical_url := build_absolute_url(req, "/")
	og_image := build_absolute_url(req, "/images/og-image.png")
	b := strings.builder_make(context.temp_allocator)
	ui.render_page(
		&b,
		"Ahmed Shaamil",
		render_profile_body,
		description = "Product & Development Specialist",
		canonical_url = canonical_url,
		og_title = "Ahmed Shaamil",
		og_image = og_image,
		og_description = "Product & Development Specialist",
		twitter_card = "summary_large_image",
		twitter_title = "Ahmed Shaamil",
		twitter_description = "Product & Development Specialist",
		twitter_image = og_image,
	)
	security.apply_headers(res)
	http.response_set_html(res, strings.to_string(b))
}
