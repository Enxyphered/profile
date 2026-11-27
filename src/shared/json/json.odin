package json

import "core:strings"

escape :: proc(input: string) -> string {
	builder := strings.builder_make(context.temp_allocator)
	for index in 0 ..< len(input) {
		character := input[index]
		switch character {
		case '"':
			strings.write_string(&builder, "\\\"")
		case '\\':
			strings.write_string(&builder, "\\\\")
		case '\n':
			strings.write_string(&builder, "\\n")
		case '\r':
			strings.write_string(&builder, "\\r")
		case '\t':
			strings.write_string(&builder, "\\t")
		case:
			strings.write_byte(&builder, character)
		}
	}
	return strings.to_string(builder)
}
