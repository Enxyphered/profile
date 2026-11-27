package url_encoding

import "core:fmt"
import "core:strings"

encode :: proc(input: string) -> string {
	builder := strings.builder_make(context.temp_allocator)
	for index in 0 ..< len(input) {
		character := input[index]
		if (character >= 'A' && character <= 'Z') || (character >= 'a' && character <= 'z') || (character >= '0' && character <= '9') || character == '-' || character == '_' || character == '.' || character == '~' {
			strings.write_byte(&builder, character)
		} else {
			fmt.sbprintf(&builder, "%%%02X", character)
		}
	}
	return strings.to_string(builder)
}
