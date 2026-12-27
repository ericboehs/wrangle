#include "include/CEcho.h"
#include <algorithm>
#include <cmath>
#include "modules/audio_processing/aec3/echo_canceller3.h"
#include "modules/audio_processing/audio_buffer.h"

constexpr int frame = 160, rate = 16000;
struct Filter {
    static webrtc::EchoCanceller3Config config(bool split) {
        webrtc::EchoCanceller3Config cfg;
        cfg.filter.export_linear_aec_output = split;
        return cfg;
    }
    explicit Filter(bool split = false) : echo(config(split), std::nullopt, rate, 1, 1) {}
    webrtc::EchoCanceller3 echo;
    webrtc::AudioBuffer linear{rate, 1, rate, 1, rate, 1};
    webrtc::AudioBuffer render{rate, 1, rate, 1, rate, 1};
    webrtc::AudioBuffer capture{rate, 1, rate, 1, rate, 1};
    void run(const float *mic, const float *ref, float *out, float *gentle = nullptr) {
        for (int i = 0; i < frame; ++i) {
            render.channels()[0][i] = ref[i]*32768.f;
            capture.channels()[0][i] = mic[i]*32768.f;
        }
        echo.AnalyzeRender(&render);
        echo.AnalyzeCapture(&capture);
        echo.ProcessCapture(&capture, gentle ? &linear : nullptr, false);
        if (gentle) for (int i = 0; i < frame; ++i) gentle[i] = linear.channels()[0][i]/32768.f;
        for (int i = 0; i < frame; ++i) out[i] = capture.channels()[0][i]/32768.f;
    }
};
#include "Split.h"

extern "C" Split *create_split() { return new Split; }
extern "C" void destroy_split(Split *s) { delete s; }
extern "C" float split_frame(Split *s, const float *mic, const float *ref, int missing, float *strong, float *speech) {
    return s->process(mic,ref,missing,strong,speech);
}
