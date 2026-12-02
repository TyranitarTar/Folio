#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef bool (*FolioPicoCancelled)(void *);

void *folio_pico_open(const char *folder, int32_t threads, bool plapre3, char *error, size_t error_size);
void folio_pico_close(void *engine);
float *folio_pico_generate(void *engine, const int32_t *tokens, size_t token_count,
                           const float *prefix, size_t prefix_count, const float *speaker, size_t speaker_count,
                           FolioPicoCancelled cancelled, void *context, size_t *sample_count,
                           char *error, size_t error_size);
void folio_pico_free(float *samples);

#ifdef __cplusplus
}
#endif
