package contact

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import mailer "../../shared/mailer"

MAX_DAILY_REQUESTS :: 2
OTP_TTL :: 10 * time.Minute
RESEND_COOLDOWN :: 30 * time.Second
MAX_VERIFY_ATTEMPTS :: 5

Contact_State :: enum {
	Default,
	Otp_Verification,
	Rate_Limit_Error,
	Otp_Already_Sent,
	Otp_Incorrect,
	Confirmed,
}

Contact_View_Model :: struct {
	state:       Contact_State,
	name:        string,
	company:     string,
	contact:     string,
	digits:      [6]string,
	stamp_label: string,
	stamp_msg:   string,
	has_error:   bool,
}

normalize_contact :: proc(
	raw: string,
	allocator := context.temp_allocator,
) -> (
	normalized: string,
	channel: Delivery_Channel,
	ok: bool,
) {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 do return "", .Email, false

	at_idx := strings.index_byte(trimmed, '@')
	if at_idx >= 0 {
		// Reject whitespace or multiple '@'
		for i in 0 ..< len(trimmed) {
			c := trimmed[i]
			if c <= ' ' || (c == '@' && i != at_idx) {
				return "", .Email, false
			}
		}
		local := trimmed[:at_idx]
		domain := trimmed[at_idx + 1:]
		dot_idx := strings.index_byte(domain, '.')
		if len(local) == 0 || len(domain) < 3 || dot_idx <= 0 || domain[len(domain) - 1] == '.' || strings.contains(domain, "..") {
			return "", .Email, false
		}
		return strings.to_lower(trimmed, allocator), .Email, true
	}

	// Phone normalization: optional leading '+', digits only, ignoring separators.
	b := strings.builder_make(allocator)
	digits := 0
	for i in 0 ..< len(trimmed) {
		c := trimmed[i]
		if c >= '0' && c <= '9' {
			strings.write_byte(&b, c)
			digits += 1
		} else if c == '+' && i == 0 {
			strings.write_byte(&b, c)
		} else if c == ' ' || c == '-' || c == '(' || c == ')' || c == '.' {
			continue
		} else {
			return "", .SMS, false
		}
	}

	if digits < 7 || digits > 15 {
		return "", .SMS, false
	}
	res := strings.to_string(b)
	if !strings.has_prefix(res, "+") && digits == 7 {
		return fmt.aprintf("+960%s", res, allocator = allocator), .SMS, true
	}
	return res, .SMS, true
}

default_contact_view_model :: proc() -> Contact_View_Model {
	return Contact_View_Model{state = .Default}
}

submit_contact_request :: proc(
	store: ^Contact_Store,
	raw_name: string,
	raw_company: string,
	raw_contact: string,
	now := time.Time{},
	out_allocator := context.temp_allocator,
) -> Contact_View_Model {
	// 1. Timestamp & trimming
	curr_time := now._nsec == 0 ? time.now() : now

	name := strings.trim_space(raw_name)
	company := strings.trim_space(raw_company)
	contact := strings.trim_space(raw_contact)

	// 2. Input validation (no lock)
	if len(name) == 0 || len(company) == 0 || len(contact) == 0 {
		return Contact_View_Model{
			state       = .Default,
			name        = strings.clone(name, out_allocator),
			company     = strings.clone(company, out_allocator),
			contact     = strings.clone(contact, out_allocator),
			has_error   = true,
			stamp_label = "Missing Details",
			stamp_msg   = "Please fill in your name, company, and email or phone number.",
		}
	}

	norm_contact, channel, valid := normalize_contact(contact, context.temp_allocator)
	if !valid {
		return Contact_View_Model{
			state       = .Default,
			name        = strings.clone(name, out_allocator),
			company     = strings.clone(company, out_allocator),
			contact     = strings.clone(contact, out_allocator),
			has_error   = true,
			stamp_label = "Invalid Contact",
			stamp_msg   = "Please enter a valid email address or phone number.",
		}
	}

	// 3. Lock & prune
	sync.lock(&store.mu)
	locked := true
	defer if locked do sync.unlock(&store.mu)
	today := day_stamp_from_time(curr_time)
	prune_stale_entries(store, curr_time, today)

	// 4. Active challenge check
	if existing, has_active := store.challenges[norm_contact]; has_active {
		return Contact_View_Model{
			state       = .Otp_Already_Sent,
			name        = strings.clone(existing.name, out_allocator),
			company     = strings.clone(existing.company, out_allocator),
			contact     = strings.clone(existing.display_contact, out_allocator),
			has_error   = true,
			stamp_label = "Code Already Sent",
			stamp_msg   = "A verification code was already sent to this contact. Please check your inbox or wait a moment.",
		}
	}

	// 5. Daily rate-limit check
	if get_daily_count(store, norm_contact, today) >= MAX_DAILY_REQUESTS {
		return Contact_View_Model{
			state       = .Rate_Limit_Error,
			name        = strings.clone(name, out_allocator),
			company     = strings.clone(company, out_allocator),
			contact     = strings.clone(contact, out_allocator),
			has_error   = true,
			stamp_label = "Daily Limit (2/2)",
			stamp_msg   = "This contact has already been used twice today. Please try again tomorrow.",
		}
	}

	// 6. Create & store challenge
	code := generate_otp_code()
	ch := Otp_Challenge{
		code                  = code,
		name                  = strings.clone(name, store.allocator),
		company               = strings.clone(company, store.allocator),
		display_contact       = strings.clone(contact, store.allocator),
		channel               = channel,
		created_at            = curr_time,
		expires_at            = time.time_add(curr_time, OTP_TTL),
		resend_cooldown_until = time.time_add(curr_time, RESEND_COOLDOWN),
		failed_attempts       = 0,
	}
	upsert_challenge(store, norm_contact, ch)
	increment_daily_count(store, norm_contact, today)

	// 7. Unlock & send
	code_str := string(code[:])
	dest := norm_contact if channel == .SMS else contact
	sender := store.sender
	locked = false
	sync.unlock(&store.mu)
	_ = sender(channel, dest, code_str, name, company)

	// 8. Return
	return Contact_View_Model{
		state   = .Otp_Verification,
		name    = strings.clone(name, out_allocator),
		company = strings.clone(company, out_allocator),
		contact = strings.clone(contact, out_allocator),
	}
}

verify_otp :: proc(
	store: ^Contact_Store,
	raw_contact: string,
	raw_code: string,
	now := time.Time{},
	out_allocator := context.temp_allocator,
) -> Contact_View_Model {
	// 1. Timestamp, contact normalization & digit extraction
	curr_time := now._nsec == 0 ? time.now() : now
	norm_contact, _, valid := normalize_contact(raw_contact, context.temp_allocator)
	if !valid {
		return Contact_View_Model{
			state       = .Default,
			has_error   = true,
			stamp_label = "Session Expired",
			stamp_msg   = "Please enter your details again to request a new verification code.",
		}
	}

	submitted_code, digit_slots := extract_otp_digits(raw_code, out_allocator)

	// 2. Lock & prune
	sync.lock(&store.mu)
	locked := true
	defer if locked do sync.unlock(&store.mu)
	today := day_stamp_from_time(curr_time)
	prune_stale_entries(store, curr_time, today)

	// 3. Active challenge lookup
	ch, found := store.challenges[norm_contact]
	if !found {
		return Contact_View_Model{
			state       = .Default,
			contact     = strings.clone(strings.trim_space(raw_contact), out_allocator),
			has_error   = true,
			stamp_label = "Code Expired",
			stamp_msg   = "Your verification code has expired. Please request a new code.",
		}
	}

	// 4. Constant-time code verification
	if !constant_time_otp_equal(ch.code, submitted_code) {
		ch.failed_attempts += 1
		if ch.failed_attempts >= MAX_VERIFY_ATTEMPTS {
			name_copy := strings.clone(ch.name, out_allocator)
			company_copy := strings.clone(ch.company, out_allocator)
			contact_copy := strings.clone(ch.display_contact, out_allocator)
			// 6. Clear challenge & return
			remove_challenge(store, norm_contact)
			return Contact_View_Model{
				state       = .Default,
				name        = name_copy,
				company     = company_copy,
				contact     = contact_copy,
				has_error   = true,
				stamp_label = "Too Many Attempts",
				stamp_msg   = "Too many incorrect attempts. Please request a new verification code.",
			}
		}
		store.challenges[norm_contact] = ch
		return Contact_View_Model{
			state       = .Otp_Incorrect,
			name        = strings.clone(ch.name, out_allocator),
			company     = strings.clone(ch.company, out_allocator),
			contact     = strings.clone(ch.display_contact, out_allocator),
			digits      = digit_slots,
			has_error   = true,
			stamp_label = "Invalid Code",
			stamp_msg   = "The verification code you entered is incorrect. Please check and try again.",
		}
	}

	// 5. Record confirmed request & notify owner
	name_copy := strings.clone(ch.name, out_allocator)
	company_copy := strings.clone(ch.company, out_allocator)
	contact_copy := strings.clone(ch.display_contact, out_allocator)

	append(
		&store.confirmed,
		Confirmed_Request{
			name        = strings.clone(ch.name, store.allocator),
			company     = strings.clone(ch.company, store.allocator),
			contact     = strings.clone(ch.display_contact, store.allocator),
			verified_at = curr_time,
		},
	)

	fmt.printfln(
		"[CONTACT VERIFIED] name=%q company=%q contact=%q",
		ch.name,
		ch.company,
		ch.display_contact,
	)

	Notify_Args :: struct {
		name, company, contact: string,
	}
	args := new(Notify_Args)
	args.name = strings.clone(ch.name)
	args.company = strings.clone(ch.company)
	args.contact = strings.clone(ch.display_contact)
	if t := thread.create_and_start_with_data(args, proc(raw: rawptr) {
		a := cast(^Notify_Args)raw
		defer {
			delete(a.name)
			delete(a.company)
			delete(a.contact)
			free(a)
			free_all(context.temp_allocator)
		}
		_ = mailer.send_owner_sms(a.name, a.company, a.contact)
		if mailer.is_email_configured() {
			_ = mailer.send_owner_email(a.name, a.company, a.contact)
		}
	}, self_cleanup = true); t == nil {
		delete(args.name)
		delete(args.company)
		delete(args.contact)
		free(args)
	}

	// 6. Clear challenge & return
	remove_challenge(store, norm_contact)

	return Contact_View_Model{
		state       = .Confirmed,
		name        = name_copy,
		company     = company_copy,
		contact     = contact_copy,
		stamp_label = "Verified",
		stamp_msg   = "Speak Soon.",
	}
}

resend_otp :: proc(
	store: ^Contact_Store,
	raw_contact: string,
	now := time.Time{},
	out_allocator := context.temp_allocator,
) -> Contact_View_Model {
	// 1. Timestamp, contact normalization & digit extraction
	curr_time := now._nsec == 0 ? time.now() : now
	norm_contact, _, valid := normalize_contact(raw_contact, context.temp_allocator)
	if !valid {
		return Contact_View_Model{
			state       = .Default,
			has_error   = true,
			stamp_label = "Session Expired",
			stamp_msg   = "Please enter your details again to request a new verification code.",
		}
	}

	// 2. Lock & prune
	sync.lock(&store.mu)
	locked := true
	defer if locked do sync.unlock(&store.mu)
	today := day_stamp_from_time(curr_time)
	prune_stale_entries(store, curr_time, today)

	// 3. Active challenge lookup
	ch, found := store.challenges[norm_contact]
	if !found {
		return Contact_View_Model{
			state       = .Default,
			contact     = strings.clone(strings.trim_space(raw_contact), out_allocator),
			has_error   = true,
			stamp_label = "Code Expired",
			stamp_msg   = "Your previous code expired. Please submit your contact details again.",
		}
	}

	if time.diff(curr_time, ch.resend_cooldown_until) > 0 {
		return Contact_View_Model{
			state       = .Otp_Already_Sent,
			name        = strings.clone(ch.name, out_allocator),
			company     = strings.clone(ch.company, out_allocator),
			contact     = strings.clone(ch.display_contact, out_allocator),
			has_error   = true,
			stamp_label = "Code Already Sent",
			stamp_msg   = "A verification code was already sent to this contact. Please check your inbox or wait a moment.",
		}
	}

	ch.code = generate_otp_code()
	ch.created_at = curr_time
	ch.expires_at = time.time_add(curr_time, OTP_TTL)
	ch.resend_cooldown_until = time.time_add(curr_time, RESEND_COOLDOWN)
	ch.failed_attempts = 0
	store.challenges[norm_contact] = ch

	code_str := string(ch.code[:])
	name_copy := strings.clone(ch.name, out_allocator)
	company_copy := strings.clone(ch.company, out_allocator)
	contact_copy := strings.clone(ch.display_contact, out_allocator)
	dest := norm_contact if ch.channel == .SMS else contact_copy
	sender := store.sender
	locked = false
	sync.unlock(&store.mu)
	_ = sender(ch.channel, dest, code_str, name_copy, company_copy)

	return Contact_View_Model{
		state   = .Otp_Verification,
		name    = name_copy,
		company = company_copy,
		contact = contact_copy,
	}
}
