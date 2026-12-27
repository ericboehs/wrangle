#!/bin/bash
# Run from an empty scratch directory, NOT from the repository. Apple silicon.
set -euo pipefail
adapter=$(cd "$(dirname "$0")" && pwd)/Adapters.cc
fetch() {
  if [[ ! -e $1 ]]; then
    curl -fLsS "$2" -o "$1"
  fi
  echo "$3  $1" | shasum -a 256 -c -
  tar xzf "$1"
}
fetch speex.tar.gz https://downloads.xiph.org/releases/speex/speexdsp-1.2.1.tar.gz \
  8c777343e4a6399569c72abc38a95b24db56882c83dbdb6c6424a5f4aeb54d3d
fetch webrtc.tar.gz https://freedesktop.org/software/pulseaudio/webrtc-audio-processing/webrtc-audio-processing-2.1.tar.gz \
  35e86b986d02ea15f3d04741a1a5a735ba399bc0fac0ee089c39480e35fc3253
fetch absl.tar.gz https://codeload.github.com/abseil/abseil-cpp/tar.gz/refs/tags/20240722.1 \
  40cee67604060a7c8794d931538cb55f4d444073e556980c88b6c49bb9b19bb7

speex=speexdsp-1.2.1
rtc=webrtc-audio-processing-2.1/webrtc
absl=abseil-cpp-20240722.1
mkdir speex aec3
# The configure-generated types for Darwin, without running configure.
printf 'typedef short spx_int16_t;\ntypedef unsigned short spx_uint16_t;\ntypedef int spx_int32_t;\ntypedef unsigned int spx_uint32_t;\n' > speex/speexdsp_config_types.h

compile() {
  local name=$1
  shift
  printf '%s\0' "$@" | xargs -0 -P 3 -n 1 bash -ec '
    src=$0
    case "$src" in
      *.c) compiler=(clang -std=c11) ;;
      *) compiler=(clang++ -std=c++17) ;;
    esac
    "${compiler[@]}" -MMD -O3 -DNDEBUG $FLAGS -c "$src" -o "$OUT/${src##*/}.o"
  '
  clang++ -dynamiclib "$name"/*.o -framework Accelerate -framework CoreFoundation -o "$name.dylib"
}
export OUT=speex FLAGS="-I$speex/include -Ispeex -DSPEEX -DFLOATING_POINT -DUSE_SMALLFT -DUSE_NEON -DVAR_ARRAYS -DEXPORT="
time compile speex "$adapter" "$speex"/libspeexdsp/{mdf,preprocess,filterbank,fftwrap,smallft}.c

export OUT=aec3 FLAGS="-I$rtc -I$absl -DWEBRTC_MAC -DWEBRTC_POSIX -DWEBRTC_ARCH_ARM64 -DWEBRTC_APM_DEBUG_DUMP=0 -DWEBRTC_LIBRARY_IMPL"
aec=()
for file in "$rtc"/modules/audio_processing/aec3/*.cc; do
  [[ $file == *_avx2.cc ]] || aec+=("$file")
done
time compile aec3 "$adapter" "${aec[@]}" \
  "$rtc"/modules/audio_processing/{audio_buffer,high_pass_filter,logging/apm_data_dumper,splitting_filter,three_band_filter_bank,utility/cascaded_biquad_filter}.cc \
  "$rtc"/rtc_base/{checks,experiments/field_trial_parser,logging,memory/aligned_malloc,platform_thread_types,race_checker,string_encode,string_utils,strings/string_builder,system_time,time_utils}.cc \
  "$rtc"/api/audio/echo_canceller3_config.cc "$rtc"/system_wrappers/source/{field_trial,metrics}.cc \
  "$rtc"/common_audio/{audio_util,resampler/push_sinc_resampler,resampler/sinc_resampler,third_party/ooura/fft_size_128/ooura_fft}.cc \
  "$rtc"/common_audio/signal_processing/splitting_filter.c \
  "$absl"/absl/base/internal/raw_logging.cc "$absl"/absl/strings/{ascii,charconv,internal/charconv_bigint,internal/charconv_parse,internal/memutil,match,numbers}.cc
