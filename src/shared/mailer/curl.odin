package mailer

import "core:c"
import "core:fmt"
import "core:strings"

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
CURLOPT_URL :: 10002
@(private)
CURLOPT_POSTFIELDS :: 10015
@(private)
CURLOPT_HTTPHEADER :: 10023
@(private)
CURLOPT_POSTFIELDSIZE :: 60
@(private)
CURLINFO_RESPONSE_CODE :: 0x200002

@(private)
foreign curl {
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
http_post :: proc(url: string, headers: []string, body: string) -> (status: int, ok: bool) {
	handle := curl_easy_init()
	if handle == nil {
		return 0, false
	}
	defer curl_easy_cleanup(handle)

	url_cstring := strings.clone_to_cstring(url, context.temp_allocator)
	curl_easy_setopt(handle, CURLOPT_URL, url_cstring)

	header_list: ^curl_slist
	defer if header_list != nil {
		curl_slist_free_all(header_list)
	}
	for header in headers {
		header_cstring := strings.clone_to_cstring(header, context.temp_allocator)
		header_list = curl_slist_append(header_list, header_cstring)
	}
	if header_list != nil {
		curl_easy_setopt(handle, CURLOPT_HTTPHEADER, header_list)
	}

	body_cstring := strings.clone_to_cstring(body, context.temp_allocator)
	curl_easy_setopt(handle, CURLOPT_POSTFIELDS, body_cstring)
	curl_easy_setopt(handle, CURLOPT_POSTFIELDSIZE, c.long(len(body)))

	perform_result := curl_easy_perform(handle)
	if perform_result != 0 {
		fmt.eprintfln("[MAILER] curl error: %s", curl_easy_strerror(perform_result))
		return 0, false
	}

	http_status_code: c.long
	curl_easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &http_status_code)
	return int(http_status_code), true
}
