package mailer

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import config "../config"
import json "../json"
import url_encoding "../url_encoding"

@(private)
MAX_OWNER_SMS_BYTES :: 320

@(private)
global_config: config.Mailer_Config

@(private)
escape_html :: proc(s: string, allocator := context.temp_allocator) -> string {
	if strings.index_any(s, "&<>\"'") < 0 {
		return s
	}
	b := strings.builder_make(allocator)
	for i := 0; i < len(s); i += 1 {
		switch s[i] {
		case '&':
			strings.write_string(&b, "&amp;")
		case '<':
			strings.write_string(&b, "&lt;")
		case '>':
			strings.write_string(&b, "&gt;")
		case '"':
			strings.write_string(&b, "&quot;")
		case '\'':
			strings.write_string(&b, "&#39;")
		case:
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

@(private)
strip_crlf :: proc(s: string, allocator := context.temp_allocator) -> string {
	if strings.index_any(s, "\r\n") < 0 {
		return s
	}
	b := strings.builder_make(allocator)
	for i := 0; i < len(s); i += 1 {
		if s[i] != '\r' && s[i] != '\n' {
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

@(private)
is_ascii_digits :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for b in transmute([]u8)s {
		if b < '0' || b > '9' {
			return false
		}
	}
	return true
}

@(private)
is_valid_email_local_char :: proc(c: u8) -> bool {
	if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') {
		return true
	}
	switch c {
	case '.', '!', '#', '$', '%', '&', '*', '+', '-', '/', '=', '?', '^', '_', '`', '{', '|', '}', '~':
		return true
	}
	return false
}

@(private)
is_valid_domain_label :: proc(label: string) -> bool {
	if len(label) == 0 || len(label) > 63 {
		return false
	}
	if label[0] == '-' || label[len(label) - 1] == '-' {
		return false
	}
	for i in 0 ..< len(label) {
		c := label[i]
		is_alpha := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
		is_digit := c >= '0' && c <= '9'
		if !is_alpha && !is_digit && c != '-' {
			return false
		}
	}
	return true
}

// is_valid_email validates a single bare email address (no display names, angle brackets, quotes, commas, or control chars).
@(private)
is_valid_email :: proc(addr: string) -> bool {
	if len(addr) == 0 || len(addr) > 254 {
		return false
	}

	at_idx := -1
	for i in 0 ..< len(addr) {
		c := addr[i]
		if c <= ' ' || c >= 0x7F {
			return false
		}
		if c == '@' {
			if at_idx >= 0 {
				return false
			}
			at_idx = i
		}
	}

	if at_idx <= 0 || at_idx >= len(addr) - 1 {
		return false
	}

	local := addr[:at_idx]
	domain := addr[at_idx + 1:]

	if len(local) > 64 || local[0] == '.' || local[len(local) - 1] == '.' || strings.contains(local, "..") {
		return false
	}
	for i in 0 ..< len(local) {
		if !is_valid_email_local_char(local[i]) {
			return false
		}
	}

	if len(domain) < 3 || len(domain) > 253 || domain[0] == '.' || domain[len(domain) - 1] == '.' || strings.contains(domain, "..") {
		return false
	}

	last_label := ""
	label_count := 0
	rest := domain
	for len(rest) > 0 {
		dot := strings.index_byte(rest, '.')
		label: string
		if dot < 0 {
			label = rest
			rest = ""
		} else {
			label = rest[:dot]
			rest = rest[dot + 1:]
		}
		if !is_valid_domain_label(label) {
			return false
		}
		last_label = label
		label_count += 1
	}

	if label_count < 2 || len(last_label) < 2 {
		return false
	}
	has_alpha := false
	for i in 0 ..< len(last_label) {
		c := last_label[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
			has_alpha = true
			break
		}
	}
	return has_alpha
}

@(private)
truncate_utf8 :: proc(s: string, max_bytes: int) -> string {
	if len(s) <= max_bytes {
		return s
	}
	if max_bytes <= 0 {
		return ""
	}
	last_valid := 0
	for _, idx in s {
		if idx > max_bytes {
			return s[:last_valid]
		}
		last_valid = idx
	}
	return s[:last_valid]
}

init :: proc(mailer_config: config.Mailer_Config) {
	global_config = mailer_config
	if !is_email_configured() {
		fmt.eprintln("[MAILER] Mailer credentials not configured; email sending disabled")
	}
}

is_email_configured :: proc() -> bool {
	return len(global_config.cloudflare_account_id) > 0 && len(global_config.cloudflare_api_token) > 0 && len(global_config.from) > 0
}

send_html_email :: proc(to: string, subject: string, html_body: string, text_body := "") -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	trimmed_to := strings.trim_space(to)
	trimmed_from := strings.trim_space(global_config.from)
	if !is_email_configured() || !is_valid_email(trimmed_to) || !is_valid_email(trimmed_from) {
		return false
	}

	clean_subject := strip_crlf(subject)
	plain := text_body if len(text_body) > 0 else clean_subject
	json_body := fmt.tprintf(
		`{{"to":"%s","from":"%s","subject":"%s","html":"%s","text":"%s"}}`,
		json.escape(trimmed_to),
		json.escape(trimmed_from),
		json.escape(clean_subject),
		json.escape(html_body),
		json.escape(plain),
	)

	account_id := strip_crlf(global_config.cloudflare_account_id)
	api_token := strip_crlf(global_config.cloudflare_api_token)
	url := fmt.tprintf("https://api.cloudflare.com/client/v4/accounts/%s/email/sending/send", account_id)
	headers := [?]string{
		fmt.tprintf("Authorization: Bearer %s", api_token),
		"Content-Type: application/json",
	}

	status, ok := http_post(url, headers[:], json_body)
	if !ok {
		return false
	}
	if status < 200 || status >= 300 {
		fmt.eprintfln("[MAILER] Cloudflare API error: HTTP %d", status)
		return false
	}
	return true
}

send_otp_email :: proc(to: string, name: string, code: string) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if !is_email_configured() || len(strings.trim_space(to)) == 0 {
		return false
	}
	escaped_name := escape_html(name)
	escaped_code := escape_html(code)
	html := fmt.tprintf(
		`<!DOCTYPE html>
<html>
<body style="margin:0;padding:0;background-color:#0b0b0d;color:#eceae4;font-family:-apple-system,BlinkMacSystemFont,'Inter',sans-serif;">
  <table role="presentation" width="100%%" cellspacing="0" cellpadding="0" style="width:100%%;background-color:#131316;border-top:1px solid rgba(236,234,228,0.12);border-bottom:1px solid rgba(236,234,228,0.12);">
    <tr>
      <td style="padding:36px 36px 28px;border-bottom:1px solid rgba(236,234,228,0.12);">
        <div style="font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11px;letter-spacing:0.18em;text-transform:uppercase;color:#7c7a74;margin-bottom:14px;">Verification</div>
        <h1 style="margin:0;font-family:Georgia,'Times New Roman',serif;font-weight:400;font-size:28px;line-height:1.15;color:#eceae4;">Hello %s,</h1>
      </td>
    </tr>
    <tr>
      <td style="padding:32px 36px;">
        <p style="margin:0 0 24px;font-size:15px;line-height:1.65;color:#7c7a74;">Use the 6-digit verification code below to confirm your reach-out request.</p>
        <div style="text-align:center;">
          <div style="display:inline-block;padding:20px 24px;background-color:#0b0b0d;border:1px solid rgba(236,234,228,0.12);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:32px;letter-spacing:0.28em;color:#eceae4;text-align:center;">%s</div>
        </div>
      </td>
    </tr>
    <tr>
      <td style="padding:20px 36px;border-top:1px solid rgba(236,234,228,0.12);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11px;letter-spacing:0.12em;text-transform:uppercase;color:#7c7a74;">
        Ahmed Shaamil &mdash; <a href="https://shaamilahmed.com" style="color:#7c7a74;text-decoration:none;">shaamilahmed.com</a>
      </td>
    </tr>
  </table>
</body>
</html>`,
		escaped_name,
		escaped_code,
	)
	text_body := fmt.tprintf("Hello %s,\n\nYour 6-digit verification code is: %s\n", name, code)
	return send_html_email(to, "Your verification code", html, text_body)
}

send_owner_email :: proc(name: string, company: string, contact: string) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if !is_email_configured() || len(strings.trim_space(global_config.to_owner)) == 0 {
		return false
	}
	subject := "Reach out request"
	escaped_name := escape_html(name)
	escaped_company := escape_html(company)
	escaped_contact := escape_html(contact)
	html := fmt.tprintf(
		`<!DOCTYPE html>
<html>
<body style="margin:0;padding:0;background-color:#0b0b0d;color:#eceae4;font-family:-apple-system,BlinkMacSystemFont,'Inter',sans-serif;">
  <table role="presentation" width="100%%" cellspacing="0" cellpadding="0" style="width:100%%;background-color:#131316;border-top:1px solid rgba(236,234,228,0.12);border-bottom:1px solid rgba(236,234,228,0.12);">
    <tr>
      <td style="padding:36px 36px 28px;border-bottom:1px solid rgba(236,234,228,0.12);">
        <div style="font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11px;letter-spacing:0.18em;text-transform:uppercase;color:#7c7a74;margin-bottom:14px;">Verified Reach Out</div>
        <h1 style="margin:0;font-family:Georgia,'Times New Roman',serif;font-weight:400;font-size:28px;line-height:1.15;color:#eceae4;">%s</h1>
      </td>
    </tr>
    <tr>
      <td style="padding:28px 36px;">
        <div style="padding-bottom:18px;margin-bottom:18px;border-bottom:1px solid rgba(236,234,228,0.12);">
          <div style="font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:10px;letter-spacing:0.16em;text-transform:uppercase;color:#7c7a74;margin-bottom:6px;">Resort / Company</div>
          <div style="font-family:Georgia,'Times New Roman',serif;font-size:19px;color:#eceae4;">%s</div>
        </div>
        <div>
          <div style="font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:10px;letter-spacing:0.16em;text-transform:uppercase;color:#7c7a74;margin-bottom:6px;">Contact</div>
          <div style="font-family:Georgia,'Times New Roman',serif;font-size:19px;color:#eceae4;">%s</div>
        </div>
      </td>
    </tr>
    <tr>
      <td style="padding:20px 36px;border-top:1px solid rgba(236,234,228,0.12);font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11px;letter-spacing:0.12em;text-transform:uppercase;color:#7c7a74;">
        Ahmed Shaamil &mdash; <a href="https://shaamilahmed.com" style="color:#7c7a74;text-decoration:none;">shaamilahmed.com</a>
      </td>
    </tr>
  </table>
</body>
</html>`,
		escaped_name,
		escaped_company,
		escaped_contact,
	)
	text_body := fmt.tprintf("Verified Reach Out\n\nName: %s\nResort / Company: %s\nContact: %s\n", name, company, contact)
	return send_html_email(global_config.to_owner, subject, html, text_body)
}

send_sms :: proc(to: string, body: string) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	trimmed_to := strings.trim_space(to)
	trimmed_from := strings.trim_space(global_config.twilio_from)
	if len(trimmed_to) == 0 || len(global_config.twilio_account_sid) == 0 || len(global_config.twilio_api_key_sid) == 0 || len(global_config.twilio_api_key_secret) == 0 || len(trimmed_from) == 0 {
		return false
	}
	target := trimmed_to
	if !strings.has_prefix(target, "+") && len(target) == 7 && is_ascii_digits(target) {
		target = fmt.tprintf("+960%s", target)
	}

	api_key_sid := strip_crlf(global_config.twilio_api_key_sid)
	api_key_secret := strip_crlf(global_config.twilio_api_key_secret)
	credentials := fmt.tprintf("%s:%s", api_key_sid, api_key_secret)
	auth_base64 := base64.encode(transmute([]u8)credentials, allocator = context.temp_allocator)
	form := fmt.tprintf("To=%s&From=%s&Body=%s", url_encoding.encode(target), url_encoding.encode(trimmed_from), url_encoding.encode(body))

	account_sid := strip_crlf(global_config.twilio_account_sid)
	url := fmt.tprintf("https://api.twilio.com/2010-04-01/Accounts/%s/Messages.json", account_sid)
	headers := [?]string{
		fmt.tprintf("Authorization: Basic %s", auth_base64),
		"Content-Type: application/x-www-form-urlencoded",
	}

	status, ok := http_post(url, headers[:], form)
	if !ok {
		return false
	}
	if status < 200 || status >= 300 {
		fmt.eprintfln("[MAILER] Twilio error: HTTP %d", status)
		return false
	}
	return true
}

send_owner_sms :: proc(name: string, company: string, contact: string) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if len(strings.trim_space(global_config.owner_phone)) == 0 {
		return false
	}
	body := fmt.tprintf("Verification code confirmed for reach out request: %s, %s, %s", name, company, contact)
	if len(body) > MAX_OWNER_SMS_BYTES {
		body = fmt.tprintf("%s...", truncate_utf8(body, MAX_OWNER_SMS_BYTES - 3))
	}
	return send_sms(global_config.owner_phone, body)
}
