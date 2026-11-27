package mailer

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"

when ODIN_OS == .Windows {
	foreign import curl "../../../lib/curl/libcurl.dll.a"
} else {
	foreign import curl "system:curl"
}

@(private)
CURL :: distinct rawptr
@(private)
curl_slist :: struct {}

@(private)
CURL_GLOBAL_DEFAULT :: c.long(3)

@(private)
CURLOPT_WRITEDATA :: 10001
@(private)
CURLOPT_URL :: 10002
@(private)
CURLOPT_TIMEOUT :: 13
@(private)
CURLOPT_POSTFIELDS :: 10015
@(private)
CURLOPT_HTTPHEADER :: 10023
@(private)
CURLOPT_POSTFIELDSIZE_LARGE :: 30120
@(private)
CURLOPT_CONNECTTIMEOUT :: 78
@(private)
CURLOPT_NOSIGNAL :: 99
@(private)
CURLOPT_WRITEFUNCTION :: 20011
@(private)
CURLINFO_RESPONSE_CODE :: 0x200002

@(private)
DEFAULT_CONNECT_TIMEOUT_SECONDS :: c.long(5)
@(private)
DEFAULT_REQUEST_TIMEOUT_SECONDS :: c.long(8)

@(private)
foreign curl {
	curl_global_init :: proc(flags: c.long) -> c.int ---
	curl_easy_init :: proc() -> CURL ---
	curl_easy_cleanup :: proc(handle: CURL) ---
	curl_easy_setopt :: proc(handle: CURL, option: c.int, #c_vararg args: ..any) -> c.int ---
	curl_easy_perform :: proc(handle: CURL) -> c.int ---
	curl_easy_getinfo :: proc(handle: CURL, info: c.int, #c_vararg args: ..any) -> c.int ---
	curl_easy_strerror :: proc(code: c.int) -> cstring ---
	curl_slist_append :: proc(list: ^curl_slist, str: cstring) -> ^curl_slist ---
	curl_slist_free_all :: proc(list: ^curl_slist) ---
}

@(private)
curl_init_once: sync.Once
@(private)
curl_init_ok: bool

@(private)
ensure_curl_global_init :: proc() {
	res := curl_global_init(CURL_GLOBAL_DEFAULT)
	if res != 0 {
		fmt.eprintfln("[MAILER] curl_global_init failed: %s", curl_easy_strerror(res))
		return
	}
	curl_init_ok = true
}

global_init :: proc() -> bool {
	sync.once_do(&curl_init_once, ensure_curl_global_init)
	return curl_init_ok
}

@(private)
curl_setopt :: proc(handle: CURL, option: c.int, name: string, value: $T) -> bool {
	res := curl_easy_setopt(handle, option, value)
	if res != 0 {
		fmt.eprintfln("[MAILER] curl_easy_setopt(%s) failed: %s", name, curl_easy_strerror(res))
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

	handle := curl_easy_init()
	if handle == nil {
		fmt.eprintln("[MAILER] curl_easy_init failed")
		return 0, false
	}
	defer curl_easy_cleanup(handle)

	url_cstring := strings.clone_to_cstring(url, context.temp_allocator)
	if !curl_setopt(handle, CURLOPT_URL, "CURLOPT_URL", url_cstring) {
		return 0, false
	}

	connect_timeout := connect_timeout_secs > 0 ? connect_timeout_secs : DEFAULT_CONNECT_TIMEOUT_SECONDS
	request_timeout := timeout_secs > 0 ? timeout_secs : DEFAULT_REQUEST_TIMEOUT_SECONDS
	if !curl_setopt(handle, CURLOPT_CONNECTTIMEOUT, "CURLOPT_CONNECTTIMEOUT", connect_timeout) {
		return 0, false
	}
	if !curl_setopt(handle, CURLOPT_TIMEOUT, "CURLOPT_TIMEOUT", request_timeout) {
		return 0, false
	}
	when ODIN_OS != .Windows {
		if !curl_setopt(handle, CURLOPT_NOSIGNAL, "CURLOPT_NOSIGNAL", c.long(1)) {
			return 0, false
		}
	}

	if !curl_setopt(handle, CURLOPT_WRITEFUNCTION, "CURLOPT_WRITEFUNCTION", curl_write_discard) {
		return 0, false
	}
	if !curl_setopt(handle, CURLOPT_WRITEDATA, "CURLOPT_WRITEDATA", rawptr(nil)) {
		return 0, false
	}

	header_list: ^curl_slist
	defer if header_list != nil {
		curl_slist_free_all(header_list)
	}
	for header in headers {
		header_cstring := strings.clone_to_cstring(header, context.temp_allocator)
		next := curl_slist_append(header_list, header_cstring)
		if next == nil {
			fmt.eprintln("[MAILER] curl_slist_append failed")
			return 0, false
		}
		header_list = next
	}
	if header_list != nil {
		if !curl_setopt(handle, CURLOPT_HTTPHEADER, "CURLOPT_HTTPHEADER", header_list) {
			return 0, false
		}
	}

	post_data: rawptr = raw_data(body) if len(body) > 0 else transmute(rawptr)cstring("")
	if !curl_setopt(handle, CURLOPT_POSTFIELDS, "CURLOPT_POSTFIELDS", post_data) {
		return 0, false
	}
	if !curl_setopt(handle, CURLOPT_POSTFIELDSIZE_LARGE, "CURLOPT_POSTFIELDSIZE_LARGE", i64(len(body))) {
		return 0, false
	}

	perform_result := curl_easy_perform(handle)
	if perform_result != 0 {
		fmt.eprintfln("[MAILER] curl error: %s", curl_easy_strerror(perform_result))
		return 0, false
	}

	http_status_code: c.long
	if res := curl_easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &http_status_code); res != 0 {
		fmt.eprintfln("[MAILER] curl_easy_getinfo(CURLINFO_RESPONSE_CODE) failed: %s", curl_easy_strerror(res))
		return 0, false
	}
	return int(http_status_code), true
}
