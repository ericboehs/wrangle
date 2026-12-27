// Stateful 16 kHz mono AEC3 adapter. No audio device access.
#include <Accelerate/Accelerate.h>

struct Split : Filter {
    static constexpr int span = 5600, n = 640, lag = 64, fft = 512;
    float history[span+n] = {}, recent[n] = {}, previous[frame] = {}, overlap[frame] = {};
    int delay = -1, frames = 0, hold = 0, pending = -1, silent = 0;
    float gain = 1;
    FFTSetup setup = vDSP_create_fftsetup(9, kFFTRadix2);
    float window[2*frame];
    Split() : Filter(true) {
        for (int j = 0; j < 2*frame; ++j) window[j] = sin(M_PI*(j+.5)/(2*frame));
    }
    ~Split() { vDSP_destroy_fftsetup(setup); }

    // Search on first differences. Estimate the speaker gain only on strong matches.
    void align() {
        float x[span+n-1], y[n-1], scores[span+1], yy;
        vDSP_vsub(history, 1, history+1, 1, x, 1, span+n-1);
        vDSP_vsub(recent, 1, recent+1, 1, y, 1, n-1);
        vDSP_svesq(y, 1, &yy, n-1);
        if (yy < .0001f) return;
        vDSP_conv(x, 1, y, 1, scores, 1, span+1, n-1);
        double power = 0;
        for (int i = 0; i < n-1; ++i) power += x[i]*x[i];
        float best = .17f;
        int match = -1;
        for (int i = 0; i <= span; ++i) {
            if (i) power += double(x[i+n-2])*x[i+n-2] - double(x[i-1])*x[i-1];
            float score = scores[i]*scores[i] / (yy * std::max(power, .0001));
            if (score > best) { best = score; match = i; }
        }
        if (match < 0) return;
        int next = span-match;
        if (delay >= 0 && std::abs(next-delay) > frame) {
            if (best < .36f) return;
            if (pending < 0 || std::abs(pending-next) > 8) {
                pending = next;
                return;
            }
            hold = 120;
        }
        pending = -1;
        float a, b;
        vDSP_svesq(history+match, 1, &a, n);
        vDSP_svesq(recent, 1, &b, n);
        float estimate = std::clamp(sqrtf(b/std::max(a,.0001f)), .03f, 3.f);
        if (delay < 0) gain = estimate;
        else if (best > .4f) gain += .18f*(estimate-gain);
        delay = next;
    }

    struct Spectrum {
        float r[fft] = {}, i[fft] = {};
        DSPSplitComplex z{r,i};
        void transform(Split &s, const float *input) {
            vDSP_vmul(input,1,s.window,1,r,1,2*frame);
            vDSP_fft_zip(s.setup,&z,1,9,FFT_FORWARD);
        }
        float power(int k) const { return r[k]*r[k]+i[k]*i[k]; }
    };
    struct Band { float render, residual, re, im; } bands[64] = {};

    // Return independent power relative to predicted playback. Compare complex
    // cross-power over adjacent bins and time; a coherent residual is still echo.
    float process(const float *mic, const float *ref, bool missing, float *strong, float *speech) {
        float clean[2*frame];
        std::copy_n(previous,frame,clean);
        run(mic,ref,strong,clean+frame);
        std::copy_n(clean+frame,frame,previous);
        std::move(history+frame,history+span+n,history);
        std::copy_n(ref,frame,history+span+n-frame);
        std::move(recent+frame,recent+n,recent);
        std::copy_n(mic,frame,recent+n-frame);
        if (++frames % 4 == 0) align();
        float peak;
        vDSP_maxmgv(ref,1,&peak,frame);
        silent = peak < .0001f && !missing ? silent+1 : 0;
        if (missing) hold = 120;
        const float *aligned = history+span+n-2*frame-lag-std::max(0,delay);
        Spectrum x, y;
        x.transform(*this,aligned);
        y.transform(*this,clean);
        float independent = 0, predicted = 0;
        for (int b = 0; b < 64; ++b) {
            auto &s = bands[b];
            float xx = 0, yy = 0, re = 0, im = 0;
            for (int k = b*4; k < b*4+4; ++k) {
                xx += x.power(k); yy += y.power(k);
                re += x.r[k]*y.r[k]+x.i[k]*y.i[k];
                im += x.r[k]*y.i[k]-x.i[k]*y.r[k];
            }
            s = {.72f*s.render+xx, .72f*s.residual+yy, .72f*s.re+re, .72f*s.im+im};
            float coherence = (s.re*s.re+s.im*s.im)/std::max(1e-12f,s.render*s.residual);
            float echo = gain*gain*(.7f*xx+.084f*s.render);
            float excess = std::max(0.f, yy*(1-coherence)-.16f*echo);
            if (b > 0 && b < 48) { independent += excess; predicted += echo; }
            float weight = .10f + .90f*std::min(1.f, 1.6f*excess/(yy+1e-9f));
            for (int k = b*4; k < b*4+4; ++k) {
                y.r[k] *= weight; y.i[k] *= weight;
                if (k) { y.r[fft-k] *= weight; y.i[fft-k] *= weight; }
            }
        }
        vDSP_fft_zip(setup,&y.z,1,9,FFT_INVERSE);
        for (int i = 0; i < frame; ++i) {
            speech[i] = overlap[i]+window[i]*y.r[i]/fft;
            overlap[i] = window[frame+i]*y.r[frame+i]/fft;
        }
        // A missing render interval cannot establish independence. During
        // reconvergence require stronger evidence; do not stall the segmenter.
        if (hold) --hold;
        if (silent > 35) return independent / .04f;
        if (missing || hold > 80) return 0;
        return independent / (.04f+predicted) / (hold || delay < 0 ? 10.f : 1.f);
    }
};
