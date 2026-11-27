package profile

import "core:strings"
import http "../../../lib/odnet/odnetlib"
import ui "../../shared/ui"

@(private)
contact_slot_proc: ui.Slot_Proc

register_routes :: proc(s: ^http.Server, contact_slot: ui.Slot_Proc = nil) {
	contact_slot_proc = contact_slot
	http.server_get(s, "/", handle_profile)
}

@(private)
render_profile_body :: proc(b: ^strings.Builder, user_data: rawptr = nil) {
	render_profile_page(b, contact_slot_proc, nil)
}

handle_profile :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)

	b := strings.builder_make(context.temp_allocator)
	ui.render_page(&b, "Ahmed Shaamil", render_profile_body)
	http.response_set_html(res, strings.to_string(b))
}
