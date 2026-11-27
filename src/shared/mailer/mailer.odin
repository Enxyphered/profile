package mailer

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import config "../config"
import json "../json"
import url_encoding "../url_encoding"

@(private)
global_config: config.Mailer_Config

init :: proc(mailer_config: config.Mailer_Config) {
	global_config = mailer_config
	if !is_email_configured() {
		fmt.eprintln("[MAILER] Mailer credentials not configured; email sending disabled")
	}
}

is_email_configured :: proc() -> bool {
	return len(global_config.cloudflare_account_id) > 0 && len(global_config.cloudflare_api_token) > 0
}

send_html_email :: proc(to: string, subject: string, html_body: string, text_body := "") -> bool {
	if !is_email_configured() {
		return false
	}

	plain := text_body if len(text_body) > 0 else subject
	json_body := fmt.tprintf(
		`{{"to":"%s","from":"%s","subject":"%s","html":"%s","text":"%s"}}`,
		json.escape(to),
		json.escape(global_config.from),
		json.escape(subject),
		json.escape(html_body),
		json.escape(plain),
	)

	url := fmt.tprintf("https://api.cloudflare.com/client/v4/accounts/%s/email/sending/send", global_config.cloudflare_account_id)
	headers := [?]string{
		fmt.tprintf("Authorization: Bearer %s", global_config.cloudflare_api_token),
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
		name,
		code,
	)
	return send_html_email(to, "Your verification code", html)
}

send_owner_email :: proc(name: string, company: string, contact: string) -> bool {
	subject := "Reach out request"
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
		name,
		company,
		contact,
	)
	return send_html_email(global_config.to_owner, subject, html)
}

send_sms :: proc(to: string, body: string) -> bool {
	if len(global_config.twilio_account_sid) == 0 || len(global_config.twilio_api_key_sid) == 0 || len(global_config.twilio_api_key_secret) == 0 || len(global_config.twilio_from) == 0 {
		return false
	}
	target := to
	if !strings.has_prefix(target, "+") && len(target) == 7 {
		target = fmt.tprintf("+960%s", target)
	}

	credentials := fmt.tprintf("%s:%s", global_config.twilio_api_key_sid, global_config.twilio_api_key_secret)
	auth_base64 := base64.encode(transmute([]u8)credentials, allocator = context.temp_allocator)
	form := fmt.tprintf("To=%s&From=%s&Body=%s", url_encoding.encode(target), url_encoding.encode(global_config.twilio_from), url_encoding.encode(body))

	url := fmt.tprintf("https://api.twilio.com/2010-04-01/Accounts/%s/Messages.json", global_config.twilio_account_sid)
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
	body := fmt.tprintf("Verification code confirmed for reach out request: %s, %s, %s", name, company, contact)
	return send_sms(global_config.owner_phone, body)
}
