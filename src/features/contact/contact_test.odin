package contact

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import http "../../../lib/odnet/odnetlib"

@(private)
Mock_Capture :: struct {
	calls:       int,
	last_chan:   Delivery_Channel,
	last_dest:   string,
	last_code:   [6]u8,
	last_name:   string,
	last_comp:   string,
}

@(private, thread_local)
mock_capture: Mock_Capture

@(private)
http_test_mu: sync.Mutex

@(private)
mock_otp_sender :: proc(
	channel: Delivery_Channel,
	destination: string,
	code: string,
	name: string,
	company: string,
) -> bool {
	mock_capture.calls += 1
	mock_capture.last_chan = channel
	mock_capture.last_dest = destination
	copy(mock_capture.last_code[:], code)
	mock_capture.last_name = name
	mock_capture.last_comp = company
	return true
}

@(private)
mock_owner_notifier :: proc(name, company, contact: string) {}

@(test)
test_normalize_contact :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	norm, ch, ok := normalize_contact("  Elena@Soneva.COM ")
	testing.expect(t, ok, "Valid email should normalize")
	testing.expect_value(t, ch, Delivery_Channel.Email)
	testing.expect_value(t, norm, "elena@soneva.com")

	pnorm, pch, pok := normalize_contact("+960 777-1234")
	testing.expect(t, pok, "Valid phone should normalize")
	testing.expect_value(t, pch, Delivery_Channel.SMS)
	testing.expect_value(t, pnorm, "+9607771234")

	_, _, bad_email := normalize_contact("elena@")
	testing.expect(t, !bad_email, "Incomplete email should fail")

	_, _, bad_phone := normalize_contact("123")
	testing.expect(t, !bad_phone, "Short phone should fail")

	overlong := strings.repeat("a", MAX_CONTACT_LEN + 1, context.temp_allocator)
	_, _, bad_len := normalize_contact(overlong)
	testing.expect(t, !bad_len, "Contact exceeding MAX_CONTACT_LEN should fail")
}

@(test)
test_contact_six_state_flow :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	mock_capture = {}

	store: Contact_Store
	store_init(&store, context.allocator, mock_otp_sender, mock_owner_notifier)
	defer store_destroy(&store)

	base_time := time.Time{_nsec = 1_760_000_000_000_000_000}

	// State 01 validation error on empty input
	vm_empty := submit_contact_request(&store, "", "Soneva", "elena@soneva.com", base_time)
	testing.expect_value(t, vm_empty.state, Contact_State.Default)
	testing.expect(t, vm_empty.has_error, "Missing name should flag error")
	testing.expect_value(t, mock_capture.calls, 0)

	// State 02: valid request issues OTP
	vm_otp := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "Elena@Soneva.com", base_time)
	testing.expect_value(t, vm_otp.state, Contact_State.Otp_Verification)
	testing.expect_value(t, mock_capture.calls, 1)
	testing.expect_value(t, mock_capture.last_chan, Delivery_Channel.Email)

	// State 04: duplicate request while OTP is active -> Code Already Sent
	vm_dup := submit_contact_request(
		&store,
		"Elena Vance",
		"Soneva Fushi",
		"elena@soneva.com",
		time.time_add(base_time, 10 * time.Second),
	)
	testing.expect_value(t, vm_dup.state, Contact_State.Otp_Already_Sent)
	testing.expect_value(t, mock_capture.calls, 1)

	// State 04: early resend before cooldown -> Code Already Sent
	vm_early_resend := resend_otp(&store, "elena@soneva.com", time.time_add(base_time, 15 * time.Second))
	testing.expect_value(t, vm_early_resend.state, Contact_State.Otp_Already_Sent)
	testing.expect_value(t, mock_capture.calls, 1)

	// Valid resend after 30s cooldown -> new OTP issued
	vm_resend := resend_otp(&store, "elena@soneva.com", time.time_add(base_time, 35 * time.Second))
	testing.expect_value(t, vm_resend.state, Contact_State.Otp_Verification)
	testing.expect_value(t, mock_capture.calls, 2)

	// State 05: incorrect OTP preserves entered digits
	wrong_code := "000000" if string(mock_capture.last_code[:]) != "000000" else "999999"
	vm_wrong := verify_otp(&store, "elena@soneva.com", wrong_code, time.time_add(base_time, 40 * time.Second))
	testing.expect_value(t, vm_wrong.state, Contact_State.Otp_Incorrect)
	testing.expect_value(t, vm_wrong.digits[0], wrong_code[0:1])

	// State 06: correct OTP confirms
	vm_ok := verify_otp(
		&store,
		"elena@soneva.com",
		string(mock_capture.last_code[:]),
		time.time_add(base_time, 45 * time.Second),
	)
	testing.expect_value(t, vm_ok.state, Contact_State.Confirmed)
	testing.expect_value(t, len(store.confirmed), 1)

	// State 03: 1st submit + 1st resend already used 2/2 daily sends -> Daily Limit
	t2 := time.time_add(base_time, 1 * time.Hour)
	vm_limit := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "ELENA@SONEVA.COM", t2)
	testing.expect_value(t, vm_limit.state, Contact_State.Rate_Limit_Error)

	// Next day resets daily limit
	t_next_day := time.time_add(base_time, 25 * time.Hour)
	vm_next_day := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", t_next_day)
	testing.expect_value(t, vm_next_day.state, Contact_State.Otp_Verification)
	vm_next_day_ok := verify_otp(&store, "elena@soneva.com", string(mock_capture.last_code[:]), time.time_add(t_next_day, 5 * time.Second))
	testing.expect_value(t, vm_next_day_ok.state, Contact_State.Confirmed)
	testing.expect_value(t, len(store.confirmed), 2)
}

@(test)
test_contact_http_xss_escaping :: proc(t: ^testing.T) {
	sync.guard(&http_test_mu)
	defer free_all(context.temp_allocator)
	mock_capture = {}

	s: http.Server
	http.server_init(&s)
	store_init(&default_store, context.allocator, mock_otp_sender, mock_owner_notifier)
	store_initialized = true
	defer {
		if store_initialized {
			store_destroy(&default_store)
			store_initialized = false
		}
	}

	register_routes(&s)

	token := issue_contact_token(context.temp_allocator)
	body_str := fmt.aprintf(
		"name=%%3Cscript%%3Ealert(1)%%3C%%2Fscript%%3E&company=Aman&contact=%%2B9607778889&token=%s",
		token,
		allocator = context.allocator,
	)
	defer delete(body_str, context.allocator)
	req := http.Request{
		method = .POST,
		uri    = "/contact/request",
		path   = "/contact/request",
		body   = transmute([]u8)body_str,
	}
	res: http.Response
	http.response_init(&res)

	http.router_dispatch(&s.router, &req, &res)
	testing.expect_value(t, res.status, http.Status_Code.OK)

	html_out := string(res.body)
	testing.expect(t, !strings.contains(html_out, "<script>"), "Raw script tag must be escaped")
	testing.expect(t, strings.contains(html_out, "&lt;script&gt;alert(1)&lt;/script&gt;"), "Escaped name should appear")
}

@(test)
test_contact_http_forbidden_without_valid_token :: proc(t: ^testing.T) {
	sync.guard(&http_test_mu)
	defer free_all(context.temp_allocator)
	mock_capture = {}

	s: http.Server
	http.server_init(&s)
	store_init(&default_store, context.allocator, mock_otp_sender, mock_owner_notifier)
	store_initialized = true
	defer {
		if store_initialized {
			store_destroy(&default_store)
			store_initialized = false
		}
	}

	register_routes(&s)

	missing_body := "name=Elena&company=Soneva&contact=elena%40soneva.com"
	req_missing := http.Request{
		method = .POST,
		uri    = "/contact/request",
		path   = "/contact/request",
		body   = transmute([]u8)missing_body,
	}
	res_missing: http.Response
	http.response_init(&res_missing)
	http.router_dispatch(&s.router, &req_missing, &res_missing)
	testing.expect_value(t, res_missing.status, http.Status_Code.Forbidden)

	tampered_body := "name=Elena&company=Soneva&contact=elena%40soneva.com&token=tampered.invalid"
	req_tampered := http.Request{
		method = .POST,
		uri    = "/contact/request",
		path   = "/contact/request",
		body   = transmute([]u8)tampered_body,
	}
	res_tampered: http.Response
	http.response_init(&res_tampered)
	http.router_dispatch(&s.router, &req_tampered, &res_tampered)
	testing.expect_value(t, res_tampered.status, http.Status_Code.Forbidden)
	testing.expect_value(t, mock_capture.calls, 0)
}

@(test)
test_contact_max_verify_attempts :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	mock_capture = {}

	store: Contact_Store
	store_init(&store, context.allocator, mock_otp_sender, mock_owner_notifier)
	defer store_destroy(&store)

	base_time := time.Time{_nsec = 1_760_000_000_000_000_000}
	vm_req := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", base_time)
	testing.expect_value(t, vm_req.state, Contact_State.Otp_Verification)

	issued_code := string(mock_capture.last_code[:])
	wrong_code := "000000" if issued_code != "000000" else "999999"

	for i in 0 ..< MAX_VERIFY_ATTEMPTS - 1 {
		vm_wrong := verify_otp(
			&store,
			"elena@soneva.com",
			wrong_code,
			time.time_add(base_time, time.Duration(i + 1) * time.Second),
		)
		testing.expect_value(t, vm_wrong.state, Contact_State.Otp_Incorrect)
		testing.expect(t, vm_wrong.has_error, "Incorrect OTP attempt should flag error")
	}

	vm_locked := verify_otp(
		&store,
		"elena@soneva.com",
		wrong_code,
		time.time_add(base_time, time.Duration(MAX_VERIFY_ATTEMPTS) * time.Second),
	)
	testing.expect_value(t, vm_locked.state, Contact_State.Default)
	testing.expect(t, vm_locked.has_error, "Max failed attempts should flag error")
	testing.expect_value(t, vm_locked.stamp_label, "Too Many Attempts")
	testing.expect(t, !("elena@soneva.com" in store.challenges), "Challenge should be cleared after MAX_VERIFY_ATTEMPTS")

	vm_after := verify_otp(
		&store,
		"elena@soneva.com",
		issued_code,
		time.time_add(base_time, time.Duration(MAX_VERIFY_ATTEMPTS + 1) * time.Second),
	)
	testing.expect_value(t, vm_after.state, Contact_State.Default)
	testing.expect_value(t, vm_after.stamp_label, "Code Expired")
}

@(test)
test_contact_otp_ttl_expiration :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	mock_capture = {}

	store: Contact_Store
	store_init(&store, context.allocator, mock_otp_sender, mock_owner_notifier)
	defer store_destroy(&store)

	base_time := time.Time{_nsec = 1_760_000_000_000_000_000}
	vm_req := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", base_time)
	testing.expect_value(t, vm_req.state, Contact_State.Otp_Verification)

	expired_time := time.time_add(base_time, OTP_TTL)
	vm_verify_exp := verify_otp(&store, "elena@soneva.com", string(mock_capture.last_code[:]), expired_time)
	testing.expect_value(t, vm_verify_exp.state, Contact_State.Default)
	testing.expect(t, vm_verify_exp.has_error, "Expired verify_otp should flag error")
	testing.expect_value(t, vm_verify_exp.stamp_label, "Code Expired")

	t2 := time.time_add(expired_time, 1 * time.Minute)
	vm_req2 := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", t2)
	testing.expect_value(t, vm_req2.state, Contact_State.Otp_Verification)

	expired_time2 := time.time_add(t2, OTP_TTL)
	vm_resend_exp := resend_otp(&store, "elena@soneva.com", expired_time2)
	testing.expect_value(t, vm_resend_exp.state, Contact_State.Default)
	testing.expect(t, vm_resend_exp.has_error, "Expired resend_otp should flag error")
	testing.expect_value(t, vm_resend_exp.stamp_label, "Code Expired")
}

@(test)
test_contact_resend_respects_daily_limit :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	mock_capture = {}

	store: Contact_Store
	store_init(&store, context.allocator, mock_otp_sender, mock_owner_notifier)
	defer store_destroy(&store)

	base_time := time.Time{_nsec = 1_760_000_000_000_000_000}

	vm1 := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", base_time)
	testing.expect_value(t, vm1.state, Contact_State.Otp_Verification)
	testing.expect_value(t, mock_capture.calls, 1)

	vm1_ok := verify_otp(&store, "elena@soneva.com", string(mock_capture.last_code[:]), time.time_add(base_time, 5 * time.Second))
	testing.expect_value(t, vm1_ok.state, Contact_State.Confirmed)

	t2 := time.time_add(base_time, 1 * time.Hour)
	vm2 := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", t2)
	testing.expect_value(t, vm2.state, Contact_State.Otp_Verification)
	testing.expect_value(t, mock_capture.calls, 2)

	// Daily count is now MAX_DAILY_REQUESTS; resend_otp after cooldown must be rate-limited.
	vm_resend_limit := resend_otp(
		&store,
		"elena@soneva.com",
		time.time_add(t2, RESEND_COOLDOWN + 5 * time.Second),
	)
	testing.expect_value(t, vm_resend_limit.state, Contact_State.Rate_Limit_Error)
	testing.expect(t, vm_resend_limit.has_error, "Rate-limited resend should flag error")
	testing.expect_value(t, vm_resend_limit.stamp_label, "Daily Limit (2/2)")
	testing.expect_value(t, mock_capture.calls, 2)
}

@(test)
test_contact_http_verify_resend_reset_dispatch :: proc(t: ^testing.T) {
	sync.guard(&http_test_mu)
	defer free_all(context.temp_allocator)
	mock_capture = {}

	s: http.Server
	http.server_init(&s)
	store_init(&default_store, context.allocator, mock_otp_sender, mock_owner_notifier)
	store_initialized = true
	defer {
		if store_initialized {
			store_destroy(&default_store)
			store_initialized = false
		}
	}

	register_routes(&s)

	token := issue_contact_token(context.allocator)
	defer delete(token, context.allocator)

	// 1. POST /contact/request
	req_body := fmt.aprintf("name=Elena%%20Vance&company=Soneva&contact=elena%%40soneva.com&token=%s", token, allocator = context.allocator)
	defer delete(req_body, context.allocator)
	req := http.Request{
		method = .POST,
		uri    = "/contact/request",
		path   = "/contact/request",
		body   = transmute([]u8)req_body,
	}
	res: http.Response
	http.response_init(&res)
	http.router_dispatch(&s.router, &req, &res)
	testing.expect_value(t, res.status, http.Status_Code.OK)
	testing.expect_value(t, mock_capture.calls, 1)

	// 2. POST /contact/resend (within cooldown -> Otp_Already_Sent HTML)
	resend_body := fmt.aprintf("contact=elena%%40soneva.com&token=%s", token, allocator = context.allocator)
	defer delete(resend_body, context.allocator)
	req_resend := http.Request{
		method = .POST,
		uri    = "/contact/resend",
		path   = "/contact/resend",
		body   = transmute([]u8)resend_body,
	}
	res_resend: http.Response
	http.response_init(&res_resend)
	http.router_dispatch(&s.router, &req_resend, &res_resend)
	testing.expect_value(t, res_resend.status, http.Status_Code.OK)
	testing.expect(t, strings.contains(string(res_resend.body), "Code Already Sent"), "Resend within cooldown should render Code Already Sent")

	// 3. POST /contact/verify
	verify_body := fmt.aprintf("contact=elena%%40soneva.com&code=%s&token=%s", string(mock_capture.last_code[:]), token, allocator = context.allocator)
	defer delete(verify_body, context.allocator)
	req_verify := http.Request{
		method = .POST,
		uri    = "/contact/verify",
		path   = "/contact/verify",
		body   = transmute([]u8)verify_body,
	}
	res_verify: http.Response
	http.response_init(&res_verify)
	http.router_dispatch(&s.router, &req_verify, &res_verify)
	testing.expect_value(t, res_verify.status, http.Status_Code.OK)
	testing.expect(t, strings.contains(string(res_verify.body), "Speak Soon."), "Valid verify should render Confirmed state")
	testing.expect_value(t, len(default_store.confirmed), 1)

	// 4. POST /contact/reset
	reset_body := fmt.aprintf("token=%s", token, allocator = context.allocator)
	defer delete(reset_body, context.allocator)
	req_reset := http.Request{
		method = .POST,
		uri    = "/contact/reset",
		path   = "/contact/reset",
		body   = transmute([]u8)reset_body,
	}
	res_reset: http.Response
	http.response_init(&res_reset)
	http.router_dispatch(&s.router, &req_reset, &res_reset)
	testing.expect_value(t, res_reset.status, http.Status_Code.OK)
	testing.expect(t, strings.contains(string(res_reset.body), `action="/contact/request"`), "Reset should render default contact form")
}

@(test)
test_contact_store_confirmed_bounds_and_daily_decrement :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	store: Contact_Store
	store_init(&store, context.allocator, mock_otp_sender, mock_owner_notifier)
	defer store_destroy(&store)

	base_time := time.Time{_nsec = 1_760_000_000_000_000_000}
	today := day_stamp_from_time(base_time)

	// Fill up to MAX_CONFIRMED; prune_stale_entries must keep the 1024th entry.
	for i in 0 ..< MAX_CONFIRMED {
		append_confirmed(
			&store,
			Confirmed_Request{
				name        = fmt.aprintf("Name %d", i, allocator = store.allocator),
				company     = strings.clone("Co", store.allocator),
				contact     = fmt.aprintf("user%d@example.com", i, allocator = store.allocator),
				verified_at = base_time,
			},
		)
	}
	testing.expect_value(t, len(store.confirmed), MAX_CONFIRMED)

	prune_stale_entries(&store, base_time, today)
	testing.expect_value(t, len(store.confirmed), MAX_CONFIRMED)
	testing.expect_value(t, store.confirmed[0].name, "Name 0")

	// Appending one more evicts the oldest and keeps len == MAX_CONFIRMED.
	append_confirmed(
		&store,
		Confirmed_Request{
			name        = strings.clone("Newest", store.allocator),
			company     = strings.clone("Co", store.allocator),
			contact     = strings.clone("newest@example.com", store.allocator),
			verified_at = base_time,
		},
	)
	testing.expect_value(t, len(store.confirmed), MAX_CONFIRMED)
	testing.expect_value(t, store.confirmed[0].name, "Name 1")
	testing.expect_value(t, store.confirmed[MAX_CONFIRMED - 1].name, "Newest")

	// Daily count increment & decrement encapsulation.
	increment_daily_count(&store, "test@example.com", today)
	increment_daily_count(&store, "test@example.com", today)
	testing.expect_value(t, get_daily_count(&store, "test@example.com", today), 2)

	decrement_daily_count(&store, "test@example.com", today)
	testing.expect_value(t, get_daily_count(&store, "test@example.com", today), 1)

	decrement_daily_count(&store, "test@example.com", today)
	testing.expect_value(t, get_daily_count(&store, "test@example.com", today), 0)
	testing.expect_value(t, len(store.daily_counts), 0)
}

@(private, thread_local)
mock_sender_should_fail: bool

@(private)
failing_toggle_sender :: proc(
	channel: Delivery_Channel,
	destination: string,
	code: string,
	name: string,
	company: string,
) -> bool {
	if mock_sender_should_fail {
		return false
	}
	return mock_otp_sender(channel, destination, code, name, company)
}

@(test)
test_contact_no_pii_disclosure_before_confirmation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	mock_capture = {}

	store: Contact_Store
	store_init(&store, context.allocator, mock_otp_sender, mock_owner_notifier)
	defer store_destroy(&store)

	base_time := time.Time{_nsec = 1_760_000_000_000_000_000}
	vm_req := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", base_time)
	testing.expect_value(t, vm_req.state, Contact_State.Otp_Verification)

	// Duplicate submit by another caller must return caller's name/company, not stored PII
	vm_dup := submit_contact_request(&store, "Other Person", "Other Co", "elena@soneva.com", time.time_add(base_time, 5 * time.Second))
	testing.expect_value(t, vm_dup.state, Contact_State.Otp_Already_Sent)
	testing.expect_value(t, vm_dup.name, "Other Person")
	testing.expect_value(t, vm_dup.company, "Other Co")

	// Early resend must not leak stored name/company
	vm_early := resend_otp(&store, "elena@soneva.com", time.time_add(base_time, 10 * time.Second))
	testing.expect_value(t, vm_early.state, Contact_State.Otp_Already_Sent)
	testing.expect_value(t, vm_early.name, "")
	testing.expect_value(t, vm_early.company, "")

	// Valid resend must not leak stored name/company
	vm_resend := resend_otp(&store, "elena@soneva.com", time.time_add(base_time, RESEND_COOLDOWN + time.Second))
	testing.expect_value(t, vm_resend.state, Contact_State.Otp_Verification)
	testing.expect_value(t, vm_resend.name, "")
	testing.expect_value(t, vm_resend.company, "")

	// Rate-limited resend must not leak stored name/company
	vm_limit := resend_otp(&store, "elena@soneva.com", time.time_add(base_time, 2 * RESEND_COOLDOWN + 2 * time.Second))
	testing.expect_value(t, vm_limit.state, Contact_State.Rate_Limit_Error)
	testing.expect_value(t, vm_limit.name, "")
	testing.expect_value(t, vm_limit.company, "")

	// Incorrect OTP must not leak stored name/company
	wrong_code := "000000" if string(mock_capture.last_code[:]) != "000000" else "999999"
	vm_wrong := verify_otp(&store, "elena@soneva.com", wrong_code, time.time_add(base_time, 2 * RESEND_COOLDOWN + 5 * time.Second))
	testing.expect_value(t, vm_wrong.state, Contact_State.Otp_Incorrect)
	testing.expect_value(t, vm_wrong.name, "")
	testing.expect_value(t, vm_wrong.company, "")

	// Confirmed OTP returns stored name/company
	vm_ok := verify_otp(&store, "elena@soneva.com", string(mock_capture.last_code[:]), time.time_add(base_time, 2 * RESEND_COOLDOWN + 10 * time.Second))
	testing.expect_value(t, vm_ok.state, Contact_State.Confirmed)
	testing.expect_value(t, vm_ok.name, "Elena Vance")
	testing.expect_value(t, vm_ok.company, "Soneva Fushi")
}

@(test)
test_contact_resend_resets_attempts_and_rolls_back_on_failure :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	mock_capture = {}
	mock_sender_should_fail = false

	store: Contact_Store
	store_init(&store, context.allocator, failing_toggle_sender, mock_owner_notifier)
	defer store_destroy(&store)

	base_time := time.Time{_nsec = 1_760_000_000_000_000_000}
	vm_req := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", base_time)
	testing.expect_value(t, vm_req.state, Contact_State.Otp_Verification)
	first_code := mock_capture.last_code

	// Accumulate a failed verification attempt
	wrong_code := "000000" if string(first_code[:]) != "000000" else "999999"
	vm_wrong := verify_otp(&store, "elena@soneva.com", wrong_code, time.time_add(base_time, 5 * time.Second))
	testing.expect_value(t, vm_wrong.state, Contact_State.Otp_Incorrect)
	testing.expect_value(t, store.challenges["elena@soneva.com"].failed_attempts, 1)

	// Failed resend must roll back code, failed_attempts, cooldown, and daily_counts
	mock_sender_should_fail = true
	vm_fail := resend_otp(&store, "elena@soneva.com", time.time_add(base_time, RESEND_COOLDOWN + time.Second))
	testing.expect_value(t, vm_fail.state, Contact_State.Otp_Verification)
	testing.expect(t, vm_fail.has_error, "Failed resend should flag error")
	testing.expect_value(t, vm_fail.stamp_label, "Delivery Failed")
	testing.expect_value(t, vm_fail.name, "")
	testing.expect_value(t, vm_fail.company, "")
	testing.expect_value(t, store.challenges["elena@soneva.com"].code, first_code)
	testing.expect_value(t, store.challenges["elena@soneva.com"].failed_attempts, 1)
	testing.expect_value(t, get_daily_count(&store, "elena@soneva.com", day_stamp_from_time(base_time)), 1)

	// Successful resend after rollback resets failed_attempts to 0 and increments daily_counts to 2
	mock_sender_should_fail = false
	vm_ok_resend := resend_otp(&store, "elena@soneva.com", time.time_add(base_time, RESEND_COOLDOWN + 2 * time.Second))
	testing.expect_value(t, vm_ok_resend.state, Contact_State.Otp_Verification)
	testing.expect(t, !vm_ok_resend.has_error, "Successful resend should not flag error")
	testing.expect_value(t, store.challenges["elena@soneva.com"].failed_attempts, 0)
	testing.expect_value(t, get_daily_count(&store, "elena@soneva.com", day_stamp_from_time(base_time)), 2)
}
