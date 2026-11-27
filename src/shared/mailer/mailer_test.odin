package mailer

import "core:testing"
import config "../config"

@(test)
test_is_valid_email_accepts_valid_addresses :: proc(t: ^testing.T) {
	valid := []string{
		"user@example.com",
		"first.last+tag@sub.domain.co.uk",
		"a_b-c%1@example.mv",
		"User@Example.COM",
		"x@y.io",
	}
	for addr in valid {
		testing.expectf(t, is_valid_email(addr), "Expected valid email to pass: %q", addr)
	}
}

@(test)
test_is_valid_email_rejects_invalid_and_injection_addresses :: proc(t: ^testing.T) {
	invalid := []string{
		"",
		"   ",
		"plainaddress",
		"@example.com",
		"user@",
		"user@localhost",
		"user@example.c",
		"user@127.0.0.1",
		"a@b@example.com",
		"user name@example.com",
		"user\t@example.com",
		"user@example.com\r\nBcc: evil@attacker.com",
		"user\n@example.com",
		"user\x00@example.com",
		"user\x7f@example.com",
		"user@example.com,other@example.com",
		"Alice <alice@example.com>",
		"<alice@example.com>",
		"\"alice\"@example.com",
		"o'reilly@example.com",
		".user@example.com",
		"user.@example.com",
		"us..er@example.com",
		"user@.example.com",
		"user@example.com.",
		"user@exa..mple.com",
		"user@-example.com",
		"user@example-.com",
	}
	for addr in invalid {
		testing.expectf(t, !is_valid_email(addr), "Expected invalid email to be rejected: %q", addr)
	}
}

@(test)
test_send_html_email_rejects_invalid_to_and_from :: proc(t: ^testing.T) {
	prev := global_config
	defer { global_config = prev }

	global_config = config.Mailer_Config{
		cloudflare_account_id = "acct",
		cloudflare_api_token  = "tok",
		from                  = "noreply@example.com",
	}
	testing.expect(t, !send_html_email("bad\r\nBcc: x@y.com", "subj", "<p>hi</p>"), "CRLF in to should fail")
	testing.expect(t, !send_html_email("a@b.com,c@d.com", "subj", "<p>hi</p>"), "Comma in to should fail")
	testing.expect(t, !send_html_email("Alice <alice@example.com>", "subj", "<p>hi</p>"), "Angle brackets in to should fail")
	testing.expect(t, !send_html_email("not-an-email", "subj", "<p>hi</p>"), "Invalid syntax in to should fail")

	global_config.from = "Sender <noreply@example.com>"
	testing.expect(t, !send_html_email("valid@example.com", "subj", "<p>hi</p>"), "Angle brackets in from should fail")

	global_config.from = "noreply@example.com\r\nX-Test: 1"
	testing.expect(t, !send_html_email("valid@example.com", "subj", "<p>hi</p>"), "CRLF in from should fail")
}
