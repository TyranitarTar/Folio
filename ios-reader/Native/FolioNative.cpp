#include "FolioNative.h"
#include "../../app/src/main/cpp/pico/pico_engine.h"

#include <cstdio>
#include <cstdlib>

namespace {
void message(char *buffer, size_t size, const char *description) {
    if (buffer && size) std::snprintf(buffer, size, "%s", description);
}
}

void *folio_pico_open(const char *folder, int32_t threads, bool plapre3, char *error, size_t error_size) {
    try {
        if (!folder || threads < 1 || threads > 8) throw std::invalid_argument("Invalid voice engine configuration.");
        return new folio::pico::Engine(folder, threads, plapre3);
    } catch (const std::exception& failure) {
        message(error, error_size, failure.what());
        return nullptr;
    }
}

void folio_pico_close(void *engine) {
    delete static_cast<folio::pico::Engine *>(engine);
}

float *folio_pico_generate(void *opaque, const int32_t *tokens, size_t token_count,
                           const float *prefix, size_t prefix_count, const float *speaker, size_t speaker_count,
                           FolioPicoCancelled cancelled, void *context, size_t *sample_count,
                           char *error, size_t error_size) {
    try {
        auto *engine = static_cast<folio::pico::Engine *>(opaque);
        if (!engine || !tokens || !prefix || !speaker || !sample_count || token_count < 2 || token_count > 512 ||
            prefix_count != engine->hidden || speaker_count != 128) {
            throw std::invalid_argument("The voice engine received an invalid passage.");
        }
        std::vector<int> prompt(tokens, tokens + token_count);
        std::vector<float> projection(prefix, prefix + prefix_count);
        std::vector<float> voice(speaker, speaker + speaker_count);
        auto result = engine->generate(prompt, projection, voice, 0, 8002, 42,
                                       [&] { return cancelled && cancelled(context); });
        if (result.empty() || result.size() > 2'880'000) {
            throw std::runtime_error("The generated speech has an unsupported duration.");
        }
        auto *samples = static_cast<float *>(std::malloc(result.size() * sizeof(float)));
        if (!samples) throw std::bad_alloc();
        std::copy(result.begin(), result.end(), samples);
        *sample_count = result.size();
        return samples;
    } catch (const std::exception& failure) {
        message(error, error_size, failure.what());
        return nullptr;
    }
}

void folio_pico_free(float *samples) {
    std::free(samples);
}
