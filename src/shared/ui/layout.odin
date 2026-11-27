package ui

import "core:strings"
import html "../../../lib/odnet/odnetlib/html"

// escape_html escapes untrusted text onto context.temp_allocator for safe .odhtml interpolation.
escape_html :: proc(s: string) -> string {
	return html.escape_string(s, context.temp_allocator)
}

// render_page wraps a slice-provided slot callback inside the shared HTML document shell.
render_page :: proc(b: ^strings.Builder, title: string, body_slot: Slot_Proc, user_data: rawptr = nil) {
	render_base(b, escape_html(title), body_slot, user_data)
}
