package contact

import "core:strings"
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

@(private)
mock_capture: Mock_Capture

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
}

@(test)
test_contact_six_state_flow :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	mock_capture = {}

	store: Contact_Store
	store_init(&store, context.allocator, mock_otp_sender)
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

	// 2nd request on same day succeeds
	t2 := time.time_add(base_time, 1 * time.Hour)
	vm_second := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", t2)
	testing.expect_value(t, vm_second.state, Contact_State.Otp_Verification)
	vm_second_ok := verify_otp(&store, "elena@soneva.com", string(mock_capture.last_code[:]), time.time_add(t2, 5 * time.Second))
	testing.expect_value(t, vm_second_ok.state, Contact_State.Confirmed)

	// State 03: 3rd request on same day hits Daily Limit (2/2)
	t3 := time.time_add(base_time, 2 * time.Hour)
	vm_limit := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "ELENA@SONEVA.COM", t3)
	testing.expect_value(t, vm_limit.state, Contact_State.Rate_Limit_Error)

	// Next day resets daily limit
	t_next_day := time.time_add(base_time, 25 * time.Hour)
	vm_next_day := submit_contact_request(&store, "Elena Vance", "Soneva Fushi", "elena@soneva.com", t_next_day)
	testing.expect_value(t, vm_next_day.state, Contact_State.Otp_Verification)
}

@(test)
test_contact_http_xss_escaping :: proc(t: ^testing.T) {
	s: http.Server
	http.server_init(&s)
	defer {
		if store_initialized {
			store_destroy(&default_store)
			store_initialized = false
		}
	}

	register_routes(&s)

	body_str := "name=%3Cscript%3Ealert(1)%3C%2Fscript%3E&company=Aman&contact=%2B9607778889"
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
