#pragma once
// The three espeak-ng entry points ReadAloud uses (espeak-ng 1.52, speak_lib.h).
// Declared here so no espeak-ng headers are needed at build time.
int espeak_Initialize(int output, int buflength, const char *path, int options);
int espeak_SetVoiceByName(const char *name);
const char *espeak_TextToPhonemes(const void **textptr, int textmode, int phonememode);
