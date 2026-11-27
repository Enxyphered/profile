package security

import "core:strings"
import http "../../../lib/odnet/odnetlib"

// Content-Security-Policy tailored to the application's actual origins:
// - Scripts, images, XHR/fetch, and form submissions are restricted to 'self'.
// - Stylesheets allow 'self' and Google Fonts CSS.
// - Fonts allow 'self' and Google Fonts static font files.
// - Framing and legacy plugins are disabled.
CONTENT_SECURITY_POLICY :: "default-src 'self'; script-src 'self'; style-src 'self' https://fonts.googleapis.com; font-src 'self' https://fonts.gstatic.com; img-src 'self'; connect-src 'self'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'; object-src 'none'"

// Permissions-Policy disables sensitive browser APIs not used by the application.
PERMISSIONS_POLICY :: "camera=(), microphone=(), geolocation=(), payment=(), usb=()"

// Strict-Transport-Security enforces HTTPS for one year including subdomains.
STRICT_TRANSPORT_SECURITY :: "max-age=31536000; includeSubDomains"

@(private)
has_header :: proc(res: ^http.Response, name: string) -> bool {
	if res == nil do return false
	n := clamp(res.num_headers, 0, len(res.headers))
	for i in 0 ..< n {
		if strings.equal_fold(res.headers[i].name, name) {
			return true
		}
	}
	return false
}

@(private)
set_header_if_absent :: proc(res: ^http.Response, name: string, value: string) {
	if res == nil || has_header(res, name) {
		return
	}
	_ = http.response_add_header(res, name, value)
}

// apply_headers attaches Content-Security-Policy, Permissions-Policy, and
// Strict-Transport-Security headers to the response if not already present.
apply_headers :: proc(res: ^http.Response) {
	if res == nil do return
	set_header_if_absent(res, "Content-Security-Policy", CONTENT_SECURITY_POLICY)
	set_header_if_absent(res, "Permissions-Policy", PERMISSIONS_POLICY)
	set_header_if_absent(res, "Strict-Transport-Security", STRICT_TRANSPORT_SECURITY)
}

// not_found_handler serves odnetlib's default 404 response with security headers.
not_found_handler :: proc(req: ^http.Request, res: ^http.Response) {
	http.default_not_found(req, res)
	apply_headers(res)
}
