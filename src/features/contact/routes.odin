package contact

import "core:fmt"
import "core:strings"
import "core:sync"
import http "../../../lib/odnet/odnetlib"
import security "../../shared/security"

@(private)
default_store: Contact_Store

@(private)
default_store_once: sync.Once

@(private)
active_store: ^Contact_Store

@(private)
init_default_store :: proc() {
	store_init(&default_store)
}

ensure_default_store :: proc() {
	sync.once_do(&default_store_once, init_default_store)
}

@(private)
get_store :: proc() -> ^Contact_Store {
	if active_store != nil {
		return active_store
	}
	ensure_default_store()
	return &default_store
}

register_routes :: proc(s: ^http.Server) {
	_ = get_store()
	http.server_post(s, "/contact/request", handle_contact_request)
	http.server_post(s, "/contact/verify", handle_verify_otp)
	http.server_post(s, "/contact/resend", handle_resend_otp)
	http.server_post(s, "/contact/reset", handle_reset_contact)
}

// render_default_contact_slot implements ui.Slot_Proc so the profile slice can embed
// the default Reach Out form without importing the contact slice.
render_default_contact_slot :: proc(b: ^strings.Builder, user_data: rawptr = nil) {
	token := issue_contact_token(context.temp_allocator)
	render_contact_section(b, default_contact_view_model(), token)
}

@(private)
is_post_form_urlencoded :: proc(req: ^http.Request) -> bool {
	ct, ok := http.get_header(req, "Content-Type")
	if !ok do return true
	if semi := strings.index_byte(ct, ';'); semi >= 0 {
		ct = ct[:semi]
	}
	ct = strings.trim_space(ct)
	return len(ct) == 0 || strings.equal_fold(ct, "application/x-www-form-urlencoded")
}

@(private)
get_post_form_value :: proc(req: ^http.Request, key: string, allocator := context.temp_allocator) -> (string, bool) {
	if req == nil || len(req.body) == 0 || !is_post_form_urlencoded(req) {
		return "", false
	}
	return http.get_query_param(string(req.body), key, allocator)
}

@(private)
extract_code_from_request :: proc(req: ^http.Request) -> string {
	if code, ok := get_post_form_value(req, "code"); ok {
		trimmed := strings.trim_space(code)
		if len(trimmed) > 0 {
			return trimmed
		}
	}

	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 6 {
		key := fmt.tprintf("d%d", i)
		if val, ok := get_post_form_value(req, key); ok {
			strings.write_string(&b, strings.trim_space(val))
		}
	}
	return strings.to_string(b)
}

@(private)
render_contact_response :: proc(res: ^http.Response, vm: Contact_View_Model) {
	b := strings.builder_make(context.temp_allocator)
	token := issue_contact_token(context.temp_allocator)
	render_contact_section(&b, vm, token)
	security.apply_headers(res)
	http.response_set_html(res, strings.to_string(b))
}

@(private)
require_valid_contact_token :: proc(req: ^http.Request, res: ^http.Response) -> bool {
	token, ok := get_post_form_value(req, "token", context.temp_allocator)
	if !ok || !verify_contact_token(token) {
		render_contact_response(
			res,
			Contact_View_Model{
				state       = .Default,
				has_error   = true,
				stamp_label = "Session Expired",
				stamp_msg   = "Your session token expired. Please submit your request again.",
			},
		)
		res.status = .Forbidden
		return false
	}
	return true
}

handle_contact_request :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	store := get_store()
	if !require_valid_contact_token(req, res) do return

	name, _ := get_post_form_value(req, "name")
	company, _ := get_post_form_value(req, "company")
	contact_val, _ := get_post_form_value(req, "contact")

	vm := submit_contact_request(store, name, company, contact_val)
	render_contact_response(res, vm)
}

handle_verify_otp :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	store := get_store()
	if !require_valid_contact_token(req, res) do return

	contact_val, _ := get_post_form_value(req, "contact")
	code := extract_code_from_request(req)

	vm := verify_otp(store, contact_val, code)
	render_contact_response(res, vm)
}

handle_resend_otp :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	store := get_store()
	if !require_valid_contact_token(req, res) do return

	contact_val, _ := get_post_form_value(req, "contact")

	vm := resend_otp(store, contact_val)
	render_contact_response(res, vm)
}

handle_reset_contact :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)
	if !require_valid_contact_token(req, res) do return
	render_contact_response(res, default_contact_view_model())
}
