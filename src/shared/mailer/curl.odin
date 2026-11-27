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
CURLOPT_POSTFIELDSIZE :: 60
@(private)
CURLOPT_CONNECTTIMEOUT :: 78
@(private)
CURLOPT_NOSIGNAL :: 99
@(private)
CURLOPT_WRITEFUNCTION :: 20011
@(private)
CURLINFO_RESPONSE_CODE :: 0x200002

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

@(private)
curl_write_discard :: proc "c" (ptr: rawptr, size: c.size_t, nmemb: c.size_t, userdata: rawptr) -> c.size_t {
	return size * nmemb
}

@(private)
http_post :: proc(url: string, headers: []string, body: string) -> (status: int, ok: bool) {
	if !strings.has_prefix(url, "https://") {
		return 0, false
	}

	sync.once_do(&curl_init_once, ensure_curl_global_init)
	if !curl_init_ok {
		return 0, false
	}

	handle := curl_easy_init()
	if handle == nil {
		return 0, false
	}
	defer curl_easy_cleanup(handle)

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	url_cstring := strings.clone_to_cstring(url, context.temp_allocator)
	if curl_easy_setopt(handle, CURLOPT_URL, url_cstring) != 0 {
		return 0, false
	}

	if curl_easy_setopt(handle, CURLOPT_CONNECTTIMEOUT, c.long(10)) != 0 {
		return 0, false
	}
	if curl_easy_setopt(handle, CURLOPT_TIMEOUT, c.long(20)) != 0 {
		return 0, false
	}
	when ODIN_OS != .Windows {
		if curl_easy_setopt(handle, CURLOPT_NOSIGNAL, c.long(1)) != 0 {
			return 0, false
		}
	}

	if curl_easy_setopt(handle, CURLOPT_WRITEFUNCTION, curl_write_discard) != 0 {
		return 0, false
	}
	if curl_easy_setopt(handle, CURLOPT_WRITEDATA, rawptr(nil)) != 0 {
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
			return 0, false
		}
		header_list = next
	}
	if header_list != nil {
		if curl_easy_setopt(handle, CURLOPT_HTTPHEADER, header_list) != 0 {
			return 0, false
		}
	}

	body_cstring := strings.clone_to_cstring(body, context.temp_allocator)
	if curl_easy_setopt(handle, CURLOPT_POSTFIELDS, body_cstring) != 0 {
		return 0, false
	}
	if curl_easy_setopt(handle, CURLOPT_POSTFIELDSIZE, c.long(len(body))) != 0 {
		return 0, false
	}

	perform_result := curl_easy_perform(handle)
	if perform_result != 0 {
		fmt.eprintfln("[MAILER] curl error: %s", curl_easy_strerror(perform_result))
		return 0, false
	}

	http_status_code: c.long
	if curl_easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &http_status_code) != 0 {
		return 0, false
	}
	return int(http_status_code), true
}
