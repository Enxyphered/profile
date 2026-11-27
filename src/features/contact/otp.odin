package contact

import "core:crypto"
import "core:fmt"
import "core:strings"
import mailer "../../shared/mailer"

Delivery_Channel :: enum {
	Email,
	SMS,
}

Otp_Sender_Proc :: proc(
	channel: Delivery_Channel,
	destination: string,
	code: string,
	name: string,
	company: string,
) -> bool

default_otp_sender :: proc(
	channel: Delivery_Channel,
	destination: string,
	code: string,
	name: string,
	company: string,
) -> bool {
	channel_name := "EMAIL" if channel == .Email else "SMS"
	fmt.printfln(
		"[CONTACT DEMO OTP] channel=%s to=%q code=%s (name=%q, company=%q)",
		channel_name,
		destination,
		code,
		name,
		company,
	)
	if channel == .Email && mailer.is_email_configured() {
		return mailer.send_otp_email(destination, name, code)
	}
	if channel == .SMS {
		return mailer.send_sms(destination, fmt.tprintf("Your verification code is: %s", code))
	}
	return true
}

@(private)
generate_otp_code :: proc() -> [6]u8 {
	code: [6]u8
	buf: [16]u8
	idx := 0
	for idx < 6 {
		crypto.rand_bytes(buf[:])
		for b in buf {
			// Rejection sampling avoids modulo bias across 0..9.
			if b < 250 {
				code[idx] = '0' + (b % 10)
				idx += 1
				if idx == 6 do break
			}
		}
	}
	return code
}

@(private)
constant_time_otp_equal :: proc(expected: [6]u8, submitted: string) -> bool {
	if len(submitted) != 6 do return false
	expected_arr := expected
	return crypto.compare_constant_time(expected_arr[:], transmute([]u8)submitted) == 1
}

@(private)
extract_otp_digits :: proc(raw_code: string, allocator := context.temp_allocator) -> (clean: string, slots: [6]string) {
	b := strings.builder_make(allocator)
	count := 0
	for i in 0 ..< len(raw_code) {
		c := raw_code[i]
		if c >= '0' && c <= '9' {
			strings.write_byte(&b, c)
			if count < 6 {
				slots[count] = strings.clone(raw_code[i:i + 1], allocator)
			}
			count += 1
		}
	}
	return strings.to_string(b), slots
}
