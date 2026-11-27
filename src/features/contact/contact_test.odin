package contact

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import http "../../../lib/odnet/odnetlib"

@(private)
Mock_Capture :: struct {
	calls:         int,
	should_fail:   bool,
	last_chan:     Delivery_Channel,
	last_dest_buf: [MAX_CONTACT_LEN]u8,
	last_dest_len: int,
	last_code:     [6]u8,
	last_name_buf: [MAX_NAME_LEN]u8,
	last_name_len: int,
	last_comp_buf: [MAX_COMPANY_LEN]u8,
	last_comp_len: int,
}

@(private, thread_local)
mock_capture: Mock_Capture

@(private)
http_test_mu: sync.Mutex

@(private)
copy_into_buf :: proc(buf: []u8, s: string) -> int {
	n := min(len(s), len(buf))
	copy(buf[:n], s[:n])
	return n
}

@(private)
mock_last_dest :: proc() -> string {
	return string(mock_capture.last_dest_buf[:mock_capture.last_dest_len])
}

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
	mock_capture.last_dest_len = copy_into_buf(mock_capture.last_dest_buf[:], destination)
	copy(mock_capture.last_code[:], code)
	mock_capture.last_name_len = copy_into_buf(mock_capture.last_name_buf[:], name)
	mock_capture.last_comp_len = copy_into_buf(mock_capture.last_comp_buf[:], company)
	return !mock_capture.should_fail
}

@(private)
mock_owner_notifier :: proc(name, company, contact: string) {}

@(private)
setup_http_test :: proc(
	s: ^http.Server,
	store: ^Contact_Store,
	sender: Otp_Sender_Proc = mock_otp_sender,
	notifier: Owner_Notify_Proc = mock_owner_notifier,
) {
	mock_capture = {}
	http.server_init(s)
	store_init(store, context.allocator, sender, notifier)
	active_store = store
	register_routes(s)
}

@(private)
teardown_http_test :: proc(store: ^Contact_Store) {
	active_store = nil
	store_destroy(store)
}

@(private)
dispatch_post :: proc(
	s: ^http.Server,
	path: string,
	body: string,
	query := "",
	content_type := "",
) -> http.Response {
	// Clone onto context.allocator so handler's free_all(context.temp_allocator) does not clobber req.body/query.
	req_body := strings.clone(body, context.allocator)
	defer delete(req_body, context.allocator)
	req_query := strings.clone(query, context.allocator)
	defer delete(req_query, context.allocator)
	req_uri := fmt.aprintf("%s?%s", path, req_query, allocator = context.allocator) if len(req_query) > 0 else strings.clone(path, context.allocator)
	defer delete(req_uri, context.allocator)

	req := http.Request{
		method = .POST,
		uri    = req_uri,
		path   = path,
		query  = req_query,
		body   = transmute([]u8)req_body,
	}
	if len(content_type) > 0 {
		req.headers[0] = http.Header{name = "Content-Type", value = content_type}
		req.num_headers = 1
	}
	res: http.Response
	http.response_init(&res)
	http.router_dispatch(&s.router, &req, &res)
	return res
}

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

	local_norm, local_ch, local_ok := normalize_contact("7771234")
	testing.expect(t, local_ok, "7-digit local phone should normalize")
	testing.expect_value(t, local_ch, Delivery_Channel.SMS)
	testing.expect_value(t, local_norm, "+9607771234")

	local_sep_norm, local_sep_ch, local_sep_ok := normalize_contact(" 777-1234 ")
	testing.expect(t, local_sep_ok, "7-digit local phone with separators should normalize")
	testing.expect_value(t, local_sep_ch, Delivery_Channel.SMS)
	testing.expect_value(t, local_sep_norm, "+9607771234")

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
	wrong_code := "654321" if string(mock_capture.last_code[:]) != "654321" else "123456"
	vm_wrong := verify_otp(&store, "elena@soneva.com", wrong_code, time.time_add(base_time, 40 * time.Second))
	testing.expect_value(t, vm_wrong.state, Contact_State.Otp_Incorrect)
	for i in 0 ..< 6 {
		testing.expect_value(t, vm_wrong.digits[i], wrong_code[i:i + 1])
	}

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

	s: http.Server
	store: Contact_Store
	setup_http_test(&s, &store)
	defer teardown_http_test(&store)

	token := issue_contact_token(context.temp_allocator)
	body_str := fmt.tprintf(
		"name=%%3Cscript%%3Ealert(1)%%3C%%2Fscript%%3E&company=Aman&contact=%%2B9607778889&token=%s",
		token,
	)
	res := dispatch_post(&s, "/contact/request", body_str)
	testing.expect_value(t, res.status, http.Status_Code.OK)

	html_out := string(res.body)
	testing.expect(t, !strings.contains(html_out, "<script>"), "Raw script tag must be escaped")
	testing.expect(t, strings.contains(html_out, "&lt;script&gt;alert(1)&lt;/script&gt;"), "Escaped name should appear")
}

@(test)
test_contact_http_forbidden_without_valid_token :: proc(t: ^testing.T) {
	sync.guard(&http_test_mu)
	defer free_all(context.temp_allocator)

	s: http.Server
	store: Contact_Store
	setup_http_test(&s, &store)
	defer teardown_http_test(&store)

	endpoints := []string{
		"/contact/request",
		"/contact/verify",
		"/contact/resend",
		"/contact/reset",
	}

	for path in endpoints {
		res_missing := dispatch_post(&s, path, "name=Elena&company=Soneva&contact=elena%40soneva.com")
		testing.expect_value(t, res_missing.status, http.Status_Code.Forbidden)
		html_missing := string(res_missing.body)
		testing.expect(t, strings.contains(html_missing, `action="/contact/request"`), "403 should render recovery contact form")
		testing.expect(t, strings.contains(html_missing, "Session Expired"), "403 should render Session Expired banner")
		testing.expect(t, strings.contains(html_missing, `name="token"`), "403 should include a fresh token")

		res_tampered := dispatch_post(&s, path, "name=Elena&company=Soneva&contact=elena%40soneva.com&token=tampered.invalid")
		testing.expect_value(t, res_tampered.status, http.Status_Code.Forbidden)
		html_tampered := string(res_tampered.body)
		testing.expect(t, strings.contains(html_tampered, `action="/contact/request"`), "Tampered 403 should render recovery contact form")
		testing.expect(t, strings.contains(html_tampered, "Session Expired"), "Tampered 403 should render Session Expired banner")
	}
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

	s: http.Server
	store: Contact_Store
	setup_http_test(&s, &store)
	defer teardown_http_test(&store)

	// 1. POST /contact/request
	req_body := fmt.tprintf("name=Elena%%20Vance&company=Soneva&contact=elena%%40soneva.com&token=%s", issue_contact_token(context.temp_allocator))
	res := dispatch_post(&s, "/contact/request", req_body)
	testing.expect_value(t, res.status, http.Status_Code.OK)
	testing.expect_value(t, mock_capture.calls, 1)

	// 2. POST /contact/resend (within cooldown -> Otp_Already_Sent HTML)
	resend_body := fmt.tprintf("contact=elena%%40soneva.com&token=%s", issue_contact_token(context.temp_allocator))
	res_resend := dispatch_post(&s, "/contact/resend", resend_body)
	testing.expect_value(t, res_resend.status, http.Status_Code.OK)
	testing.expect(t, strings.contains(string(res_resend.body), "Code Already Sent"), "Resend within cooldown should render Code Already Sent")

	// 3. POST /contact/verify
	verify_body := fmt.tprintf("contact=elena%%40soneva.com&code=%s&token=%s", string(mock_capture.last_code[:]), issue_contact_token(context.temp_allocator))
	res_verify := dispatch_post(&s, "/contact/verify", verify_body)
	testing.expect_value(t, res_verify.status, http.Status_Code.OK)
	testing.expect(t, strings.contains(string(res_verify.body), "Speak Soon."), "Valid verify should render Confirmed state")
	testing.expect_value(t, len(store.confirmed), 1)

	// 4. POST /contact/reset
	reset_body := fmt.tprintf("token=%s", issue_contact_token(context.temp_allocator))
	res_reset := dispatch_post(&s, "/contact/reset", reset_body)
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

@(test)
test_contact_http_split_digits_and_trimmed_code :: proc(t: ^testing.T) {
	sync.guard(&http_test_mu)
	defer free_all(context.temp_allocator)

	s: http.Server
	store: Contact_Store
	setup_http_test(&s, &store)
	defer teardown_http_test(&store)

	// 1. Split-digit d0..d5 submission (with whitespace-only code=)
	req1 := fmt.tprintf("name=Elena%%20Vance&company=Soneva&contact=elena%%40soneva.com&token=%s", issue_contact_token(context.temp_allocator))
	res1 := dispatch_post(&s, "/contact/request", req1)
	testing.expect_value(t, res1.status, http.Status_Code.OK)

	c := string(mock_capture.last_code[:])
	split_body := fmt.tprintf(
		"contact=elena%%40soneva.com&code=%%20%%20&d0=%c&d1=%c&d2=%c&d3=%c&d4=%c&d5=%c&token=%s",
		c[0], c[1], c[2], c[3], c[4], c[5], issue_contact_token(context.temp_allocator),
	)
	res_split := dispatch_post(&s, "/contact/verify", split_body)
	testing.expect_value(t, res_split.status, http.Status_Code.OK)
	testing.expect(t, strings.contains(string(res_split.body), "Speak Soon."), "Split d0..d5 digits should verify OTP")
	testing.expect_value(t, len(store.confirmed), 1)

	// 2. Single-field code with surrounding whitespace
	req2 := fmt.tprintf("name=Elena%%20Vance&company=Soneva&contact=7771234&token=%s", issue_contact_token(context.temp_allocator))
	res2 := dispatch_post(&s, "/contact/request", req2)
	testing.expect_value(t, res2.status, http.Status_Code.OK)
	testing.expect_value(t, mock_last_dest(), "+9607771234")

	trimmed_body := fmt.tprintf("contact=7771234&code=%%20%s%%20&token=%s", string(mock_capture.last_code[:]), issue_contact_token(context.temp_allocator))
	res_trimmed := dispatch_post(&s, "/contact/verify", trimmed_body)
	testing.expect_value(t, res_trimmed.status, http.Status_Code.OK)
	testing.expect(t, strings.contains(string(res_trimmed.body), "Speak Soon."), "Whitespace-padded code should be trimmed and verified")
	testing.expect_value(t, len(store.confirmed), 2)
}

@(test)
test_contact_sender_failure_rollbacks :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	mock_capture = {}

	store: Contact_Store
	store_init(&store, context.allocator, mock_otp_sender, mock_owner_notifier)
	defer store_destroy(&store)

	base_time := time.Time{_nsec = 1_760_000_000_000_000_000}
	today := day_stamp_from_time(base_time)

	// 1. submit_contact_request rollback when sender fails
	mock_capture.should_fail = true
	vm_req_fail := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", base_time)
	testing.expect_value(t, vm_req_fail.state, Contact_State.Default)
	testing.expect(t, vm_req_fail.has_error, "Failed delivery should flag error")
	testing.expect_value(t, vm_req_fail.stamp_label, "Delivery Failed")
	testing.expect(t, !("elena@soneva.com" in store.challenges), "Failed submit should remove challenge")
	testing.expect_value(t, get_daily_count(&store, "elena@soneva.com", today), 0)

	// 2. Subsequent submit succeeds, then resend_otp fails and rolls back cooldown & daily count
	mock_capture.should_fail = false
	vm_req_ok := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", base_time)
	testing.expect_value(t, vm_req_ok.state, Contact_State.Otp_Verification)
	testing.expect_value(t, get_daily_count(&store, "elena@soneva.com", today), 1)
	original_code := strings.clone(string(mock_capture.last_code[:]), context.temp_allocator)

	resend_time := time.time_add(base_time, RESEND_COOLDOWN + 5 * time.Second)
	mock_capture.should_fail = true
	vm_resend_fail := resend_otp(&store, "elena@soneva.com", resend_time)
	testing.expect_value(t, vm_resend_fail.state, Contact_State.Otp_Verification)
	testing.expect(t, vm_resend_fail.has_error, "Failed resend should flag error")
	testing.expect_value(t, vm_resend_fail.stamp_label, "Delivery Failed")
	testing.expect_value(t, get_daily_count(&store, "elena@soneva.com", today), 1)

	// Original OTP code must still be active and verify
	vm_verify_orig := verify_otp(&store, "elena@soneva.com", original_code, time.time_add(resend_time, 1 * time.Second))
	testing.expect_value(t, vm_verify_orig.state, Contact_State.Confirmed)

	// 3. Verify resend cooldown itself is rolled back so immediate retry succeeds
	t2 := time.time_add(base_time, 1 * time.Hour)
	mock_capture.should_fail = false
	vm_req2 := submit_contact_request(&store, "Marcus Chen", "Aman", "marcus@aman.com", t2)
	testing.expect_value(t, vm_req2.state, Contact_State.Otp_Verification)

	t2_resend := time.time_add(t2, RESEND_COOLDOWN + 1 * time.Second)
	mock_capture.should_fail = true
	vm_resend2_fail := resend_otp(&store, "marcus@aman.com", t2_resend)
	testing.expect_value(t, vm_resend2_fail.stamp_label, "Delivery Failed")

	mock_capture.should_fail = false
	vm_resend2_retry := resend_otp(&store, "marcus@aman.com", t2_resend)
	testing.expect_value(t, vm_resend2_retry.state, Contact_State.Otp_Verification)
	testing.expect(t, !vm_resend2_retry.has_error, "Rolled-back cooldown should allow immediate retry")
	testing.expect_value(t, get_daily_count(&store, "marcus@aman.com", today), 2)
}

@(test)
test_contact_resend_delivery_failure_renders_error_banner :: proc(t: ^testing.T) {
	sync.guard(&http_test_mu)
	defer free_all(context.temp_allocator)
	mock_sender_should_fail = false

	s: http.Server
	store: Contact_Store
	setup_http_test(&s, &store, failing_toggle_sender, mock_owner_notifier)
	defer teardown_http_test(&store)

	// 1. Submit initial contact request (succeeds)
	req_body := fmt.tprintf(
		"name=Elena%%20Vance&company=Soneva&contact=elena%%40soneva.com&token=%s",
		issue_contact_token(context.temp_allocator),
	)
	res_req := dispatch_post(&s, "/contact/request", req_body)
	testing.expect_value(t, res_req.status, http.Status_Code.OK)

	// Expire resend cooldown so /contact/resend attempts delivery
	if ch, ok := &store.challenges["elena@soneva.com"]; ok {
		ch.resend_cooldown_until = time.time_add(time.now(), -time.Second)
	}

	// 2. Resend with failing sender -> renders Otp_Verification with Delivery Failed banner
	mock_sender_should_fail = true
	resend_body := fmt.tprintf(
		"contact=elena%%40soneva.com&token=%s",
		issue_contact_token(context.temp_allocator),
	)
	res_resend := dispatch_post(&s, "/contact/resend", resend_body)
	testing.expect_value(t, res_resend.status, http.Status_Code.OK)

	html_out := string(res_resend.body)
	testing.expect(t, strings.contains(html_out, `role="alert"`), "Resend delivery failure should render alert banner")
	testing.expect(t, strings.contains(html_out, "Delivery Failed"), "Resend delivery failure should render Delivery Failed badge")
	testing.expect(t, strings.contains(html_out, "status-banner__badge--error"), "Resend delivery failure should render error badge")
	testing.expect(t, strings.contains(html_out, "couldn&#39;t send a new verification code"), "Resend delivery failure should render escaped error message")
}

@(test)
test_contact_http_post_ignores_query_params :: proc(t: ^testing.T) {
	sync.guard(&http_test_mu)
	defer free_all(context.temp_allocator)

	s: http.Server
	store: Contact_Store
	setup_http_test(&s, &store)
	defer teardown_http_test(&store)

	// 1. Valid token & fields passed only in req.query (empty req.body) must be rejected with 403 Forbidden.
	token_q := issue_contact_token(context.temp_allocator)
	query_all := fmt.tprintf("name=Elena%%20Vance&company=Soneva&contact=elena%%40soneva.com&code=123456&token=%s", token_q)
	for path in ([]string{"/contact/request", "/contact/verify", "/contact/resend", "/contact/reset"}) {
		res := dispatch_post(&s, path, "", query_all)
		testing.expect_value(t, res.status, http.Status_Code.Forbidden)
		testing.expect(t, strings.contains(string(res.body), "Session Expired"), "Query-only token on POST must be rejected")
	}
	testing.expect_value(t, mock_capture.calls, 0)

	// 2. Non-urlencoded Content-Type must not parse req.body or fall back to req.query.
	token_json := issue_contact_token(context.temp_allocator)
	json_body := fmt.tprintf(`{{"token":"%s"}}`, token_json)
	res_json := dispatch_post(&s, "/contact/request", json_body, query_all, "application/json")
	testing.expect_value(t, res_json.status, http.Status_Code.Forbidden)
	testing.expect_value(t, mock_capture.calls, 0)

	// 3. Valid token in req.body, but form fields only in req.query must not be read.
	body_token_only := fmt.tprintf("token=%s", issue_contact_token(context.temp_allocator))
	res_req_q := dispatch_post(&s, "/contact/request", body_token_only, "name=Elena%20Vance&company=Soneva&contact=elena%40soneva.com")
	testing.expect_value(t, res_req_q.status, http.Status_Code.OK)
	testing.expect(t, strings.contains(string(res_req_q.body), "status-banner__badge--error"), "Missing body fields should fail validation")
	testing.expect_value(t, mock_capture.calls, 0)

	// Create a valid challenge via req.body so we can test /contact/verify and /contact/resend ignoring req.query.
	valid_req_body := fmt.tprintf("name=Elena%%20Vance&company=Soneva&contact=elena%%40soneva.com&token=%s", issue_contact_token(context.temp_allocator))
	res_valid_req := dispatch_post(&s, "/contact/request", valid_req_body)
	testing.expect_value(t, res_valid_req.status, http.Status_Code.OK)
	testing.expect_value(t, mock_capture.calls, 1)

	verify_query := fmt.tprintf("contact=elena%%40soneva.com&code=%s", string(mock_capture.last_code[:]))
	res_verify_q := dispatch_post(&s, "/contact/verify", fmt.tprintf("token=%s", issue_contact_token(context.temp_allocator)), verify_query)
	testing.expect_value(t, res_verify_q.status, http.Status_Code.OK)
	testing.expect_value(t, len(store.confirmed), 0)
	testing.expect(t, !strings.contains(string(res_verify_q.body), "Speak Soon."), "Query-only verify params must not confirm")

	if ch, ok := &store.challenges["elena@soneva.com"]; ok {
		ch.resend_cooldown_until = time.time_add(time.now(), -time.Second)
	}
	res_resend_q := dispatch_post(&s, "/contact/resend", fmt.tprintf("token=%s", issue_contact_token(context.temp_allocator)), "contact=elena%40soneva.com")
	testing.expect_value(t, res_resend_q.status, http.Status_Code.OK)
	testing.expect_value(t, mock_capture.calls, 1)
}
