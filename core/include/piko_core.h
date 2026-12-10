/*
 * piko_core.h — the Piko decision core's C surface (iOS). The Android app calls
 * the same functions through JNI (core/src/jni_api.rs); both are thin wrappers
 * over core/src/api.rs, so the two apps decide alike.
 *
 * Strings are UTF-8 and NUL-terminated. A string the core returns is freed with
 * piko_free_string, a buffer with piko_free_bytes. No call throws or aborts:
 * a failure answers the "nothing to do" value.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Screen kinds for piko_set_screen / piko_country_hide_reason. */
#define PIKO_SCREEN_OTHER 0
#define PIKO_SCREEN_BOOKMARKS 1
#define PIKO_SCREEN_PROFILE 2

/* Answer sources for the country store. */
#define PIKO_SOURCE_X 0
#define PIKO_SOURCE_CLOUD 1

void piko_free_string(char *s);
void piko_free_bytes(uint8_t *p, size_t len);

/* Opens the country database (created when missing). */
void piko_init(const char *db_path);

/* A settings snapshot as JSON (keys: see spec/settings.json, "core" names). */
void piko_update_config(const char *json);

/* The screen the next responses are read for. */
void piko_set_screen(int32_t kind, const char *profile_handle, int64_t profile_id);

/* The posts whose own page is open (never hidden by muting). */
void piko_set_open_posts(const int64_t *ids, size_t n);

int32_t piko_follower_count(void);

/*
 * One pass over a response body. Returns 1 when the body changed (hidden
 * entries removed, flags added): *out_body / *out_len hold the new body.
 * *out_effects receives the side effects as JSON, or NULL:
 *   {"logs":[[reason, username|null, text|null], ...],
 *    "lookups":[handle, ...],
 *    "learned":[[handle, country, accurate], ...]   (X's own answers: share with the cache),
 *    "countriesChanged":true}
 */
int32_t piko_rewrite(const uint8_t *body, size_t len, uint8_t **out_body, size_t *out_len, char **out_effects);

/*
 * piko_rewrite for one GraphQL request: url is the request URL (its operation
 * names the screen: a profile timeline, bookmarks, a conversation whose focal
 * post muting never hides), variables its "variables" JSON or NULL.
 */
int32_t piko_rewrite_request(const char *url, const char *variables, const uint8_t *body, size_t len,
                             uint8_t **out_body, size_t *out_len, char **out_effects);

/* 0 keep, 1 hide, 2 no verdict. */
int32_t piko_verdict(const char *entry_id);

/* NULL keep, "" unknown (a lookup is queued), else the reason.
 * screen_kind < 0: the current screen. */
char *piko_country_hide_reason(const char *handle, int32_t screen_kind, const char *profile, int64_t profile_id);

char *piko_country_of(const char *handle);
char *piko_flag_for(const char *country);
char *piko_region_kind(const char *country);

/* Muting's hide reason for a post at render time, or NULL. */
char *piko_muted_reason(const char *text, int64_t id);

/* The country store, for the lookup driver. */
bool piko_store_put(const char *handle, const char *country, bool accurate, int32_t source);
bool piko_store_needs(const char *handle, int32_t source, int64_t now_ms);
void piko_store_mark_asked(const char *handle, int32_t source, int64_t at_ms);

/* Voice notes without their pauses (Silero VAD v6 + clearcut's planner; the app decodes and encodes).
 * piko_voice_load: the silero_vad_v6.bin weights, once. piko_voice_plan: kept parts as start/end pairs
 * in seconds. piko_voice_splice: the kept parts crossfaded, and per part {source start, source end,
 * start in the result}. Free floats with piko_free_floats, doubles with piko_free_doubles. */
bool piko_voice_load(const uint8_t *weights, size_t len);
bool piko_voice_plan(const float *pcm, size_t n, uint32_t rate, double **kept, size_t *kept_len);
bool piko_voice_splice(const float *audio, size_t n, uint32_t rate, const double *kept, size_t kept_len,
                       float **out, size_t *out_len, double **segments, size_t *segments_len);
bool piko_voice_resample(const float *pcm, size_t n, uint32_t from, uint32_t to, float **out, size_t *out_len);
/* Background noise removed (DeepFilterNet3, as Android), same rate and length; false without a denoiser, on
 * an error or past budget_ms (0 = none). info (optional): timings or the error, free with piko_free_string. */
bool piko_voice_denoise(const float *pcm, size_t n, uint32_t rate, uint32_t budget_ms, float **out, size_t *out_len,
                        char **info);
void piko_free_floats(float *p, size_t len);
void piko_free_doubles(double *p, size_t len);

/* Reader mode (Android's ReaderModeTemplate): the page for twitter-thread.com's answer, or NULL when it
 * has no thread (date as shown, labels a JSON object: grokThread, grokAuthor, source, published,
 * totalPosts, copyPost); a page with one escaped message (NULL: "No content specified"); the script
 * the page runs. Pages keep {themeClassName} for the app. Free with piko_free_string. */
char *piko_reader_page(const uint8_t *answer, size_t len, const char *date, const char *labels);
char *piko_reader_message(const char *text);
char *piko_reader_script(bool text_only, bool hide_quoted, bool no_grok);

/* Advanced search's query from the form's fields as JSON (core/src/search.rs); "" when none was
 * filled in. Free with piko_free_string. */
char *piko_advanced_search_query(const char *fields);

/* "Mute" in the text selection menu (core/src/muted.rs): the selection as a muted word ("" when
 * nothing is left), the muted words setting with a word added (NULL when it is there already) or
 * removed. Free with piko_free_string. */
char *piko_mute_clean(const char *selection);
char *piko_mute_add(const char *list, const char *word);
char *piko_mute_remove(const char *list, const char *word);

#ifdef __cplusplus
}
#endif
