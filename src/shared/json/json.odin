package json

import "core:strings"

escape :: proc(input: string, allocator := context.temp_allocator) -> string {
	hex_digits := "0123456789abcdef"
	builder := strings.builder_make_len_cap(0, len(input), allocator)
	for index in 0 ..< len(input) {
		character := input[index]
		switch character {
		case '"':
			strings.write_string(&builder, "\\\"")
		case '\\':
			strings.write_string(&builder, "\\\\")
		case '\b':
			strings.write_string(&builder, "\\b")
		case '\f':
			strings.write_string(&builder, "\\f")
		case '\n':
			strings.write_string(&builder, "\\n")
		case '\r':
			strings.write_string(&builder, "\\r")
		case '\t':
			strings.write_string(&builder, "\\t")
		case:
			if character < 0x20 {
				strings.write_string(&builder, "\\u00")
				strings.write_byte(&builder, hex_digits[character >> 4])
				strings.write_byte(&builder, hex_digits[character & 0x0f])
			} else {
				strings.write_byte(&builder, character)
			}
		}
	}
	return strings.to_string(builder)
}
