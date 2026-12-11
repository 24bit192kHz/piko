// The core (core/include/piko_core.h) for the iOS code: PikoStart opens it on a background queue while X launches,
// so every call that reads its state first waits until it is open (at once, once it is). Not wrapped: piko_init and
// piko_update_config (the opening itself), the free functions and the voice functions (no state).
#pragma once
#import "piko_core.h"
void PikoWaitReady(void);
#define piko_advanced_search_query(...) (PikoWaitReady(), piko_advanced_search_query(__VA_ARGS__))
#define piko_country_hide_reason(...) (PikoWaitReady(), piko_country_hide_reason(__VA_ARGS__))
#define piko_country_of(...) (PikoWaitReady(), piko_country_of(__VA_ARGS__))
#define piko_flag_for(...) (PikoWaitReady(), piko_flag_for(__VA_ARGS__))
#define piko_follower_count() (PikoWaitReady(), piko_follower_count())
#define piko_mute_add(...) (PikoWaitReady(), piko_mute_add(__VA_ARGS__))
#define piko_mute_clean(...) (PikoWaitReady(), piko_mute_clean(__VA_ARGS__))
#define piko_muted_reason(...) (PikoWaitReady(), piko_muted_reason(__VA_ARGS__))
#define piko_mute_remove(...) (PikoWaitReady(), piko_mute_remove(__VA_ARGS__))
#define piko_reader_message(...) (PikoWaitReady(), piko_reader_message(__VA_ARGS__))
#define piko_reader_page(...) (PikoWaitReady(), piko_reader_page(__VA_ARGS__))
#define piko_reader_script(...) (PikoWaitReady(), piko_reader_script(__VA_ARGS__))
#define piko_region_kind(...) (PikoWaitReady(), piko_region_kind(__VA_ARGS__))
#define piko_rewrite(...) (PikoWaitReady(), piko_rewrite(__VA_ARGS__))
#define piko_rewrite_request(...) (PikoWaitReady(), piko_rewrite_request(__VA_ARGS__))
#define piko_set_open_posts(...) (PikoWaitReady(), piko_set_open_posts(__VA_ARGS__))
#define piko_set_screen(...) (PikoWaitReady(), piko_set_screen(__VA_ARGS__))
#define piko_store_mark_asked(...) (PikoWaitReady(), piko_store_mark_asked(__VA_ARGS__))
#define piko_store_needs(...) (PikoWaitReady(), piko_store_needs(__VA_ARGS__))
#define piko_store_put(...) (PikoWaitReady(), piko_store_put(__VA_ARGS__))
#define piko_verdict(...) (PikoWaitReady(), piko_verdict(__VA_ARGS__))
