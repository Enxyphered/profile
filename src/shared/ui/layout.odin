package ui

import "core:strings"
import html "../../../lib/odnet/odnetlib/html"

// escape_html escapes untrusted text onto context.temp_allocator for safe .odhtml interpolation.
escape_html :: proc(s: string) -> string {
	return html.escape_string(s, context.temp_allocator)
}

// render_page wraps a slice-provided slot callback inside the shared HTML document shell.
render_page :: proc(
	b: ^strings.Builder,
	title: string,
	body_slot: Slot_Proc,
	user_data: rawptr = nil,
	description: string = "",
	canonical_url: string = "",
	og_title: string = "",
	og_image: string = "",
	og_description: string = "",
	twitter_card: string = "",
	twitter_title: string = "",
	twitter_description: string = "",
	twitter_image: string = "",
) {
	resolved_og_title := og_title if len(og_title) > 0 else title
	render_base(
		b,
		escape_html(title),
		escape_html(description),
		escape_html(canonical_url),
		escape_html(resolved_og_title),
		escape_html(og_image),
		escape_html(og_description),
		escape_html(twitter_card),
		escape_html(twitter_title),
		escape_html(twitter_description),
		escape_html(twitter_image),
		body_slot,
		user_data,
	)
}
