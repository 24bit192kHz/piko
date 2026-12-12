// Voice posts (Android's voicepost/VoicePost.java and VoiceCard.java), see PikoVoicePost.m.
#pragma once
#import <Foundation/Foundation.h>

/// The take cleaned as Android's VoiceNotes.cleanPost does it (PikoVoice.x): pauses cut (VOICE_NOTE_CUT_SENT), background
/// noise removed (VOICE_NOTE_DENOISE), no time limit. Mono samples (free()), or NULL when the file can't be read.
/// `joins`: where, in seconds of the result, each kept part after the first starts (a pause was cut there).
FOUNDATION_EXPORT float *PikoVoicePostClean(NSURL *src, size_t *count, double *rate, double *before, BOOL *cut, BOOL *denoised,
                                            NSArray<NSNumber *> **joins);
/// Mono samples to AAC in an .m4a (192 kbps where the encoder takes it), as Android's VoiceNotes.encodePost.
FOUNDATION_EXPORT BOOL PikoVoicePostEncode(const float *samples, size_t count, double rate, NSURL *dst);
/// The Piko settings entry (VOICE_POST): a new composer, recording at once.
FOUNDATION_EXPORT void PikoVoicePostOpen(void);
