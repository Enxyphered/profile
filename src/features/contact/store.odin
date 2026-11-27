package contact

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"

Day_Stamp :: struct {
	year:  int,
	month: time.Month,
	day:   int,
}

Daily_Key :: struct {
	contact: string,
	day:     Day_Stamp,
}

Otp_Challenge :: struct {
	code:                  [6]u8,
	name:                  string,
	company:               string,
	display_contact:       string,
	channel:               Delivery_Channel,
	created_at:            time.Time,
	expires_at:            time.Time,
	resend_cooldown_until: time.Time,
	failed_attempts:       int,
}

Confirmed_Request :: struct {
	name:        string,
	company:     string,
	contact:     string,
	verified_at: time.Time,
}

Contact_Store :: struct {
	mu:           sync.Mutex,
	allocator:    mem.Allocator,
	challenges:   map[string]Otp_Challenge,
	daily_counts: map[Daily_Key]int,
	confirmed:    [dynamic]Confirmed_Request,
	sender:       Otp_Sender_Proc,
}

store_init :: proc(
	store: ^Contact_Store,
	allocator := context.allocator,
	sender: Otp_Sender_Proc = default_otp_sender,
) {
	store.allocator = allocator
	store.challenges = make(map[string]Otp_Challenge, allocator = allocator)
	store.daily_counts = make(map[Daily_Key]int, allocator = allocator)
	store.confirmed = make([dynamic]Confirmed_Request, allocator = allocator)
	store.sender = sender != nil ? sender : default_otp_sender
}

store_destroy :: proc(store: ^Contact_Store) {
	sync.mutex_guard(&store.mu)
	for key, ch in store.challenges {
		delete(key, store.allocator)
		free_challenge_strings(ch, store.allocator)
	}
	delete(store.challenges)

	for dk, _ in store.daily_counts {
		delete(dk.contact, store.allocator)
	}
	delete(store.daily_counts)

	for item in store.confirmed {
		delete(item.name, store.allocator)
		delete(item.company, store.allocator)
		delete(item.contact, store.allocator)
	}
	delete(store.confirmed)
}

@(private)
free_challenge_strings :: proc(ch: Otp_Challenge, allocator: mem.Allocator) {
	delete(ch.name, allocator)
	delete(ch.company, allocator)
	delete(ch.display_contact, allocator)
}

day_stamp_from_time :: proc(t: time.Time) -> Day_Stamp {
	y, m, d := time.date(t)
	return Day_Stamp{year = y, month = m, day = d}
}

@(private)
remove_challenge :: proc(store: ^Contact_Store, norm_contact: string) {
	if norm_contact in store.challenges {
		k, ch := delete_key(&store.challenges, norm_contact)
		delete(k, store.allocator)
		free_challenge_strings(ch, store.allocator)
	}
}

@(private)
prune_stale_entries :: proc(store: ^Contact_Store, now: time.Time, today: Day_Stamp) {
	stale_keys := make([dynamic]string, context.temp_allocator)
	for key, ch in store.challenges {
		if time.diff(ch.expires_at, now) >= 0 {
			append(&stale_keys, key)
		}
	}
	for key in stale_keys {
		remove_challenge(store, key)
	}

	stale_days := make([dynamic]Daily_Key, context.temp_allocator)
	for dk, _ in store.daily_counts {
		if dk.day != today {
			append(&stale_days, dk)
		}
	}
	for dk in stale_days {
		delete_key(&store.daily_counts, dk)
		delete(dk.contact, store.allocator)
	}
}

@(private)
increment_daily_count :: proc(store: ^Contact_Store, norm_contact: string, today: Day_Stamp) {
	key := Daily_Key{contact = norm_contact, day = today}
	if cur, ok := store.daily_counts[key]; ok {
		store.daily_counts[key] = cur + 1
	} else {
		cloned_contact := strings.clone(norm_contact, store.allocator)
		store.daily_counts[Daily_Key{contact = cloned_contact, day = today}] = 1
	}
}

@(private)
get_daily_count :: proc(store: ^Contact_Store, norm_contact: string, today: Day_Stamp) -> int {
	if cur, ok := store.daily_counts[Daily_Key{contact = norm_contact, day = today}]; ok {
		return cur
	}
	return 0
}

@(private)
upsert_challenge :: proc(
	store: ^Contact_Store,
	norm_contact: string,
	ch: Otp_Challenge,
) {
	if existing, ok := store.challenges[norm_contact]; ok {
		free_challenge_strings(existing, store.allocator)
		store.challenges[norm_contact] = ch
	} else {
		store.challenges[strings.clone(norm_contact, store.allocator)] = ch
	}
}
