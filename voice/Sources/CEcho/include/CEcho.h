#pragma once
#ifdef __cplusplus
extern "C" {
#endif
struct Split;
struct Split *create_split(void);
void destroy_split(struct Split *state);
// Four buffers of exactly 160 mono samples at 16 kHz. Returns independent power ratio.
float split_frame(struct Split *state, const float *mic, const float *ref, int missing,
                  float *strong, float *speech);
#ifdef __cplusplus
}
#endif
