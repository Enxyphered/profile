package security

import "core:strings"
import "core:testing"
import http "../../../lib/odnet/odnetlib"

@(private)
find_response_header :: proc(res: ^http.Response, name: string) -> (value: string, count: int) {
	n := clamp(res.num_headers, 0, len(res.headers))
	for i in 0 ..< n {
		if strings.equal_fold(res.headers[i].name, name) {
			if count == 0 {
				value = res.headers[i].value
			}
			count += 1
		}
	}
	return value, count
}

@(test)
test_apply_headers_sets_all_security_headers :: proc(t: ^testing.T) {
	res: http.Response
	http.response_init(&res)

	apply_headers(&res)

	csp, csp_count := find_response_header(&res, "Content-Security-Policy")
	testing.expect_value(t, csp_count, 1)
	testing.expect_value(t, csp, CONTENT_SECURITY_POLICY)

	pp, pp_count := find_response_header(&res, "Permissions-Policy")
	testing.expect_value(t, pp_count, 1)
	testing.expect_value(t, pp, PERMISSIONS_POLICY)

	hsts, hsts_count := find_response_header(&res, "Strict-Transport-Security")
	testing.expect_value(t, hsts_count, 1)
	testing.expect_value(t, hsts, STRICT_TRANSPORT_SECURITY)
}

@(test)
test_apply_headers_is_idempotent_and_preserves_custom_header :: proc(t: ^testing.T) {
	res: http.Response
	http.response_init(&res)

	custom_csp := "default-src 'none'"
	testing.expect(t, http.response_add_header(&res, "content-security-policy", custom_csp))

	apply_headers(&res)
	apply_headers(&res)

	csp, csp_count := find_response_header(&res, "Content-Security-Policy")
	testing.expect_value(t, csp_count, 1)
	testing.expect_value(t, csp, custom_csp)

	_, pp_count := find_response_header(&res, "Permissions-Policy")
	testing.expect_value(t, pp_count, 1)

	_, hsts_count := find_response_header(&res, "Strict-Transport-Security")
	testing.expect_value(t, hsts_count, 1)
}

@(test)
test_apply_headers_handles_nil_response :: proc(t: ^testing.T) {
	apply_headers(nil)
}

@(test)
test_not_found_handler_sets_404_and_security_headers :: proc(t: ^testing.T) {
	req: http.Request
	res: http.Response
	http.response_init(&res)

	not_found_handler(&req, &res)

	testing.expect_value(t, res.status, http.Status_Code.Not_Found)

	_, csp_count := find_response_header(&res, "Content-Security-Policy")
	testing.expect_value(t, csp_count, 1)

	_, pp_count := find_response_header(&res, "Permissions-Policy")
	testing.expect_value(t, pp_count, 1)

	_, hsts_count := find_response_header(&res, "Strict-Transport-Security")
	testing.expect_value(t, hsts_count, 1)
}
