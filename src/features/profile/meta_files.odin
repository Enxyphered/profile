package profile

import "core:os"
import "core:strings"
import http "../../../lib/odnet/odnetlib"
import security "../../shared/security"

@(private)
Meta_File_Alias :: struct {
	route_path:   string,
	static_path:  string,
	content_type: string,
}

@(private)
META_FILE_ALIASES := [?]Meta_File_Alias{
	{"/Robots.txt", "static/robots.txt", "text/plain; charset=utf-8"},
	{"/AI.txt", "static/ai.txt", "text/plain; charset=utf-8"},
	{"/LLM.txt", "static/llm.txt", "text/plain; charset=utf-8"},
	{"/llms.txt", "static/llm.txt", "text/plain; charset=utf-8"},
	{"/LLMs.txt", "static/llm.txt", "text/plain; charset=utf-8"},
	{"/Sitemap.xml", "static/sitemap.xml", "application/xml"},
	{"/Ads.txt", "static/ads.txt", "text/plain; charset=utf-8"},
	{"/Security.txt", "static/security.txt", "text/plain; charset=utf-8"},
	{"/Humans.txt", "static/humans.txt", "text/plain; charset=utf-8"},
}

@(private)
register_meta_file_aliases :: proc(s: ^http.Server) {
	for alias in META_FILE_ALIASES {
		http.server_get(s, alias.route_path, handle_meta_file_alias)
	}
}

@(private)
handle_meta_file_alias :: proc(req: ^http.Request, res: ^http.Response) {
	free_all(context.temp_allocator)

	for alias in META_FILE_ALIASES {
		if strings.equal_fold(req.path, alias.route_path) {
			data, err := os.read_entire_file(alias.static_path, context.temp_allocator)
			if err != nil {
				security.not_found_handler(req, res)
				return
			}
			http.response_set_body(res, data, alias.content_type)
			security.apply_headers(res)
			return
		}
	}

	security.not_found_handler(req, res)
}
