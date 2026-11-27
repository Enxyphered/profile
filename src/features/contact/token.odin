package contact

import "core:crypto"
import "core:crypto/hmac"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

CONTACT_TOKEN_TTL_SECONDS :: i64(30 * 60)

@(private)
contact_token_once: sync.Once

@(private)
contact_token_secret: [32]u8

@(private)
init_contact_token_secret :: proc() {
	crypto.rand_bytes(contact_token_secret[:])
}

@(private)
get_contact_token_secret :: proc() -> []u8 {
	sync.once_do(&contact_token_once, init_contact_token_secret)
	return contact_token_secret[:]
}

issue_contact_token :: proc(allocator := context.temp_allocator) -> string {
	now := time.to_unix_seconds(time.now())
	exp := now + CONTACT_TOKEN_TTL_SECONDS

	nonce: [16]u8
	crypto.rand_bytes(nonce[:])
	nonce_hex := string(hex.encode(nonce[:], context.temp_allocator))

	payload := fmt.tprintf("%d.%d.%s", now, exp, nonce_hex)
	payload_b64, payload_err := base64.encode(
		transmute([]u8)payload,
		base64.ENC_URL_TABLE,
		context.temp_allocator,
	)
	if payload_err != nil do return ""

	sig: [32]u8
	hmac.sum(.SHA256, sig[:], transmute([]u8)payload_b64, get_contact_token_secret())

	sig_b64, sig_err := base64.encode(sig[:], base64.ENC_URL_TABLE, context.temp_allocator)
	if sig_err != nil do return ""

	return fmt.aprintf("%s.%s", payload_b64, sig_b64, allocator = allocator)
}

verify_contact_token :: proc(token: string) -> bool {
	if len(token) == 0 do return false

	dot := strings.index_byte(token, '.')
	if dot <= 0 || dot >= len(token) - 1 do return false

	payload_b64 := token[:dot]
	sig_b64 := token[dot + 1:]
	if strings.index_byte(sig_b64, '.') != -1 do return false

	sig_bytes, sig_err := base64.decode(
		sig_b64,
		base64.DEC_URL_TABLE,
		allocator = context.temp_allocator,
	)
	if sig_err != nil || len(sig_bytes) != 32 do return false

	expected_sig: [32]u8
	hmac.sum(.SHA256, expected_sig[:], transmute([]u8)payload_b64, get_contact_token_secret())
	if crypto.compare_constant_time(expected_sig[:], sig_bytes) != 1 do return false

	payload_bytes, payload_err := base64.decode(
		payload_b64,
		base64.DEC_URL_TABLE,
		allocator = context.temp_allocator,
	)
	if payload_err != nil do return false

	parts := strings.split(string(payload_bytes), ".", context.temp_allocator)
	if len(parts) != 3 do return false

	iat, iat_ok := strconv.parse_i64(parts[0])
	exp, exp_ok := strconv.parse_i64(parts[1])
	if !iat_ok || !exp_ok || len(parts[2]) == 0 do return false
	if exp < iat do return false

	now := time.to_unix_seconds(time.now())
	return exp >= now
}
