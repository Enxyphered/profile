package mailer

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import "vendor:curl"

@(private)
DEFAULT_CONNECT_TIMEOUT_SECONDS :: c.long(5)
@(private)
DEFAULT_REQUEST_TIMEOUT_SECONDS :: c.long(8)

@(private)
curl_init_once: sync.Once
@(private)
curl_init_ok: bool

@(private)
ensure_curl_global_init :: proc() {
	res := curl.global_init(curl.GLOBAL_DEFAULT)
	if res != .E_OK {
		fmt.eprintfln("[MAILER] curl_global_init failed: %s", curl.easy_strerror(res))
		return
	}
	curl_init_ok = true
}

global_init :: proc() -> bool {
	sync.once_do(&curl_init_once, ensure_curl_global_init)
	return curl_init_ok
}

@(private)
curl_setopt :: proc(handle: ^curl.CURL, option: curl.option, name: string, value: $T) -> bool {
	res := curl.easy_setopt(handle, option, value)
	if res != .E_OK {
		fmt.eprintfln("[MAILER] curl_easy_setopt(%s) failed: %s", name, curl.easy_strerror(res))
		return false
	}
	return true
}

@(private)
curl_write_discard :: proc "c" (ptr: rawptr, size: c.size_t, nmemb: c.size_t, userdata: rawptr) -> c.size_t {
	return size * nmemb
}

@(private)
http_post :: proc(
	url: string,
	headers: []string,
	body: string,
	connect_timeout_secs := DEFAULT_CONNECT_TIMEOUT_SECONDS,
	timeout_secs := DEFAULT_REQUEST_TIMEOUT_SECONDS,
) -> (status: int, ok: bool) {
	if !strings.has_prefix(url, "https://") {
		fmt.eprintfln("[MAILER] refusing non-HTTPS URL: %s", url)
		return 0, false
	}

	if !global_init() {
		return 0, false
	}

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	handle := curl.easy_init()
	if handle == nil {
		fmt.eprintln("[MAILER] curl_easy_init failed")
		return 0, false
	}
	defer curl.easy_cleanup(handle)

	url_cstring := strings.clone_to_cstring(url, context.temp_allocator)
	if !curl_setopt(handle, .URL, "CURLOPT_URL", url_cstring) {
		return 0, false
	}

	connect_timeout := connect_timeout_secs > 0 ? connect_timeout_secs : DEFAULT_CONNECT_TIMEOUT_SECONDS
	request_timeout := timeout_secs > 0 ? timeout_secs : DEFAULT_REQUEST_TIMEOUT_SECONDS
	if !curl_setopt(handle, .CONNECTTIMEOUT, "CURLOPT_CONNECTTIMEOUT", connect_timeout) {
		return 0, false
	}
	if !curl_setopt(handle, .TIMEOUT, "CURLOPT_TIMEOUT", request_timeout) {
		return 0, false
	}
	when ODIN_OS != .Windows {
		if !curl_setopt(handle, .NOSIGNAL, "CURLOPT_NOSIGNAL", c.long(1)) {
			return 0, false
		}
	}

	if !curl_setopt(handle, .WRITEFUNCTION, "CURLOPT_WRITEFUNCTION", curl_write_discard) {
		return 0, false
	}
	if !curl_setopt(handle, .WRITEDATA, "CURLOPT_WRITEDATA", rawptr(nil)) {
		return 0, false
	}

	header_list: ^curl.slist
	defer if header_list != nil {
		curl.slist_free_all(header_list)
	}
	for header in headers {
		header_cstring := strings.clone_to_cstring(header, context.temp_allocator)
		next := curl.slist_append(header_list, header_cstring)
		if next == nil {
			fmt.eprintln("[MAILER] curl_slist_append failed")
			return 0, false
		}
		header_list = next
	}
	if header_list != nil {
		if !curl_setopt(handle, .HTTPHEADER, "CURLOPT_HTTPHEADER", header_list) {
			return 0, false
		}
	}

	post_data: rawptr = raw_data(body) if len(body) > 0 else transmute(rawptr)cstring("")
	if !curl_setopt(handle, .POSTFIELDS, "CURLOPT_POSTFIELDS", post_data) {
		return 0, false
	}
	if !curl_setopt(handle, .POSTFIELDSIZE_LARGE, "CURLOPT_POSTFIELDSIZE_LARGE", i64(len(body))) {
		return 0, false
	}

	perform_result := curl.easy_perform(handle)
	if perform_result != .E_OK {
		fmt.eprintfln("[MAILER] curl error: %s", curl.easy_strerror(perform_result))
		return 0, false
	}

	http_status_code: c.long
	if res := curl.easy_getinfo(handle, .RESPONSE_CODE, &http_status_code); res != .E_OK {
		fmt.eprintfln("[MAILER] curl_easy_getinfo(CURLINFO_RESPONSE_CODE) failed: %s", curl.easy_strerror(res))
		return 0, false
	}
	return int(http_status_code), true
}
