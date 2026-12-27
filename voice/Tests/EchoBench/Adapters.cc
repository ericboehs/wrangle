// File benchmark only. Build twice, outside SwiftPM; see README.md.
#include <algorithm>
#include <cmath>

constexpr int frame = 160, rate = 16000;
#ifdef SPEEX
#include <Accelerate/Accelerate.h>
#include <speex/speex_echo.h>
#include <speex/speex_preprocess.h>

struct Filter {
    SpeexEchoState *echo = speex_echo_state_init(frame, rate / 4);
    SpeexPreprocessState *post = speex_preprocess_state_init(frame, rate);
    Filter() {
        int hz = rate;
        speex_echo_ctl(echo, SPEEX_ECHO_SET_SAMPLING_RATE, &hz);
        speex_preprocess_ctl(post, SPEEX_PREPROCESS_SET_ECHO_STATE, echo);
    }
    ~Filter() {
        speex_preprocess_state_destroy(post);
        speex_echo_state_destroy(echo);
    }

    // Every 40 ms, locate the direct path using normalized first differences.
    // Leave 10 ms of headroom; let the MDF follow small clock changes.
    static constexpr int span = 5600, n = 4 * frame;
    float history[span+n] = {}, recent[n] = {};
    int delay = 0, frames = 0;
    void align() {
        float x[span+n-1], y[n-1], scores[span+1], xx, yy;
        vDSP_vsub(history, 1, history+1, 1, x, 1, span+n-1);
        vDSP_vsub(recent, 1, recent+1, 1, y, 1, n-1);
        vDSP_svesq(y, 1, &yy, n-1);
        if (yy < 1e-6f) return;
        vDSP_svesq(x, 1, &xx, n-1);
        vDSP_conv(x, 1, y, 1, scores, 1, span+1, n-1);
        float best = .12f;
        int lag = delay;
        double power = xx;
        for (int i = 0; i <= span; ++i) {
            if (i) power += x[i+n-2]*x[i+n-2] - x[i-1]*x[i-1];
            float score = scores[i]*scores[i] / (yy * std::max(power, 1e-5));
            if (score > best) {
                best = score;
                lag = std::max(0, span-i-frame);
            }
        }
        if (std::abs(lag-delay) > frame/2) {
            delay = lag;
            speex_echo_state_reset(echo);
        }
    }
    static short pcm(float sample) {
        return std::lrint(std::clamp(sample*32768.f, -32768.f, 32767.f));
    }
    void run(const float *mic, const float *ref, float *out) {
        std::move(history+frame, history+span+n, history);
        std::copy_n(ref, frame, history+span+n-frame);
        std::move(recent+frame, recent+n, recent);
        std::copy_n(mic, frame, recent+n-frame);
        if (++frames % 4 == 0) align();
        short capture[frame], render[frame], clean[frame];
        for (int i = 0; i < frame; ++i) {
            capture[i] = pcm(mic[i]);
            render[i] = pcm(history[span+n-frame-delay+i]);
        }
        speex_echo_cancellation(echo, capture, render, clean);
        speex_preprocess_run(post, clean);
        for (int i = 0; i < frame; ++i) out[i] = clean[i]/32768.f;
    }
};
#else
#include "modules/audio_processing/aec3/echo_canceller3.h"
#include "modules/audio_processing/audio_buffer.h"

struct Filter {
    webrtc::EchoCanceller3 echo{{}, std::nullopt, rate, 1, 1};
    webrtc::AudioBuffer render{rate, 1, rate, 1, rate, 1};
    webrtc::AudioBuffer capture{rate, 1, rate, 1, rate, 1};
    void run(const float *mic, const float *ref, float *out) {
        for (int i = 0; i < frame; ++i) {
            render.channels()[0][i] = ref[i]*32768.f;
            capture.channels()[0][i] = mic[i]*32768.f;
        }
        echo.AnalyzeRender(&render);
        echo.AnalyzeCapture(&capture);
        echo.ProcessCapture(&capture, false);
        for (int i = 0; i < frame; ++i) out[i] = capture.channels()[0][i]/32768.f;
    }
};
#endif

extern "C" Filter *create_filter() { return new Filter; }
extern "C" void destroy_filter(Filter *filter) { delete filter; }
extern "C" void process_frame(Filter *filter, const float *mic, const float *ref, float *out) {
    filter->run(mic, ref, out);
}
