package contact

import "core:fmt"
import "core:strings"
import http "../../../lib/odnet/odnetlib"

@(private)
default_store: Contact_Store

@(private)
store_initialized := false

ensure_default_store :: proc() {
	if !store_initialized {
		store_init(&default_store)
		store_initialized = true
	}
}

register_routes :: proc(s: ^http.Server) {
	ensure_default_store()
	http.server_post(s, "/contact/request", handle_contact_request)
	http.server_post(s, "/contact/verify", handle_verify_otp)
	http.server_post(s, "/contact/resend", handle_resend_otp)
	http.server_post(s, "/contact/reset", handle_reset_contact)
}

// render_default_contact_slot implements ui.Slot_Proc so the profile slice can embed
// the default Reach Out form without importing the contact slice.
render_default_contact_slot :: proc(b: ^strings.Builder, user_data: rawptr = nil) {
	render_contact_section(b, default_contact_view_model())
}

@(private)
extract_code_from_request :: proc(req: ^http.Request) -> string {
	if code, ok := http.get_form_value(req, "code"); ok && len(strings.trim_space(code)) > 0 {
		return code
	}

	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 6 {
		key := fmt.tprintf("d%d", i)
		if val, ok := http.get_form_value(req, key); ok {
			strings.write_string(&b, strings.trim_space(val))
		}
	}
	return strings.to_string(b)
}

@(private)
render_contact_response :: proc(res: ^http.Response, vm: Contact_View_Model) {
	b := strings.builder_make(context.temp_allocator)
	render_contact_section(&b, vm)
	http.response_set_html(res, strings.to_string(b))
}

handle_contact_request :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	ensure_default_store()

	name, _ := http.get_form_value(req, "name")
	company, _ := http.get_form_value(req, "company")
	contact_val, _ := http.get_form_value(req, "contact")

	vm := submit_contact_request(&default_store, name, company, contact_val)
	render_contact_response(res, vm)
}

handle_verify_otp :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	ensure_default_store()

	contact_val, _ := http.get_form_value(req, "contact")
	code := extract_code_from_request(req)

	vm := verify_otp(&default_store, contact_val, code)
	render_contact_response(res, vm)
}

handle_resend_otp :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	ensure_default_store()

	contact_val, _ := http.get_form_value(req, "contact")

	vm := resend_otp(&default_store, contact_val)
	render_contact_response(res, vm)
}

handle_reset_contact :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	render_contact_response(res, default_contact_view_model())
}
