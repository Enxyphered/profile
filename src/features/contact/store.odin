package contact

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"

MAX_CHALLENGES :: 4096
MAX_DAILY_COUNTS :: 8192
MAX_CONFIRMED :: 1024

Owner_Notify_Proc :: #type proc(name, company, contact: string)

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
	mu:             sync.Mutex,
	initialized:    bool,
	allocator:      mem.Allocator,
	challenges:     map[string]Otp_Challenge,
	daily_counts:   map[Daily_Key]int,
	confirmed:      [dynamic]Confirmed_Request,
	sender:         Otp_Sender_Proc,
	owner_notifier: Owner_Notify_Proc,
}

store_init :: proc(
	store: ^Contact_Store,
	allocator := context.allocator,
	sender: Otp_Sender_Proc = default_otp_sender,
	owner_notifier: Owner_Notify_Proc = nil,
) {
	assert(allocator.procedure != nil)
	sync.mutex_guard(&store.mu)
	if store.initialized {
		return
	}
	store.initialized = true
	store.allocator = allocator
	store.challenges = make(map[string]Otp_Challenge, allocator = allocator)
	store.daily_counts = make(map[Daily_Key]int, allocator = allocator)
	store.confirmed = make([dynamic]Confirmed_Request, allocator = allocator)
	store.sender = sender != nil ? sender : default_otp_sender
	store.owner_notifier = owner_notifier
}

store_destroy :: proc(store: ^Contact_Store) {
	sync.mutex_guard(&store.mu)
	if !store.initialized {
		return
	}
	for key, ch in store.challenges {
		delete(key, store.allocator)
		free_challenge_strings(ch, store.allocator)
	}
	delete(store.challenges)
	store.challenges = {}

	for dk, _ in store.daily_counts {
		delete(dk.contact, store.allocator)
	}
	delete(store.daily_counts)
	store.daily_counts = {}

	for item in store.confirmed {
		delete(item.name, store.allocator)
		delete(item.company, store.allocator)
		delete(item.contact, store.allocator)
	}
	delete(store.confirmed)
	store.confirmed = {}

	store.sender = nil
	store.owner_notifier = nil
	store.initialized = false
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
	assert(store.initialized && store.allocator.procedure != nil)
	if norm_contact in store.challenges {
		k, ch := delete_key(&store.challenges, norm_contact)
		delete(k, store.allocator)
		free_challenge_strings(ch, store.allocator)
	}
}

@(private)
prune_stale_entries :: proc(store: ^Contact_Store, now: time.Time, today: Day_Stamp) {
	assert(store.initialized && store.allocator.procedure != nil)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	stale_keys := make([dynamic]string, context.temp_allocator)
	defer delete(stale_keys)
	for key, ch in store.challenges {
		if time.diff(ch.expires_at, now) >= 0 {
			append(&stale_keys, key)
		}
	}
	for key in stale_keys {
		remove_challenge(store, key)
	}

	stale_days := make([dynamic]Daily_Key, context.temp_allocator)
	defer delete(stale_days)
	for dk, _ in store.daily_counts {
		if dk.day != today {
			append(&stale_days, dk)
		}
	}
	for dk in stale_days {
		delete_key(&store.daily_counts, dk)
		delete(dk.contact, store.allocator)
	}

	for len(store.confirmed) > MAX_CONFIRMED {
		evict_oldest_confirmed(store)
	}
}

@(private)
evict_oldest_confirmed :: proc(store: ^Contact_Store) {
	assert(store.initialized && store.allocator.procedure != nil)
	if len(store.confirmed) == 0 {
		return
	}
	oldest := store.confirmed[0]
	delete(oldest.name, store.allocator)
	delete(oldest.company, store.allocator)
	delete(oldest.contact, store.allocator)
	ordered_remove(&store.confirmed, 0)
}

@(private)
append_confirmed :: proc(store: ^Contact_Store, req: Confirmed_Request) {
	assert(store.initialized && store.allocator.procedure != nil)
	for len(store.confirmed) >= MAX_CONFIRMED {
		evict_oldest_confirmed(store)
	}
	append(&store.confirmed, req)
}

@(private)
increment_daily_count :: proc(store: ^Contact_Store, norm_contact: string, today: Day_Stamp) {
	assert(store.initialized && store.allocator.procedure != nil)
	key := Daily_Key{contact = norm_contact, day = today}
	if cur, ok := store.daily_counts[key]; ok {
		store.daily_counts[key] = cur + 1
		return
	}
	if len(store.daily_counts) >= MAX_DAILY_COUNTS {
		evict_key: Daily_Key
		found := false
		for dk, _ in store.daily_counts {
			if !found || dk.day != today {
				evict_key = dk
				found = true
				if dk.day != today {
					break
				}
			}
		}
		if found {
			delete_key(&store.daily_counts, evict_key)
			delete(evict_key.contact, store.allocator)
		}
	}
	cloned_contact := strings.clone(norm_contact, store.allocator)
	store.daily_counts[Daily_Key{contact = cloned_contact, day = today}] = 1
}

@(private)
decrement_daily_count :: proc(store: ^Contact_Store, norm_contact: string, today: Day_Stamp) {
	assert(store.initialized && store.allocator.procedure != nil)
	key := Daily_Key{contact = norm_contact, day = today}
	if cur, ok := store.daily_counts[key]; ok {
		if cur <= 1 {
			dk, _ := delete_key(&store.daily_counts, key)
			delete(dk.contact, store.allocator)
		} else {
			store.daily_counts[key] = cur - 1
		}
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
	assert(store.initialized && store.allocator.procedure != nil)
	if existing, ok := store.challenges[norm_contact]; ok {
		free_challenge_strings(existing, store.allocator)
		store.challenges[norm_contact] = ch
		return
	}
	if len(store.challenges) >= MAX_CHALLENGES {
		oldest_key: string
		oldest_time: time.Time
		has_oldest := false
		for k, existing in store.challenges {
			if !has_oldest || time.diff(existing.created_at, oldest_time) > 0 {
				oldest_key = k
				oldest_time = existing.created_at
				has_oldest = true
			}
		}
		if has_oldest {
			remove_challenge(store, oldest_key)
		}
	}
	store.challenges[strings.clone(norm_contact, store.allocator)] = ch
}
