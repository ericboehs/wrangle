# Third-party notices

Parts of the VNC client were written with the help of these projects. No file of theirs is included.

The voice app (`wrangle voice`) builds with FluidAudio and downloads the Parakeet Ultra model; see the end.

## File-tested echo filter

`voice/Sources/CEcho/vendor` contains unmodified source subsets of
[webrtc-audio-processing 2.1](https://freedesktop.org/software/pulseaudio/webrtc/)
(Google and WebRTC contributors, BSD-3-Clause; see `COPYING`, `AUTHORS`, `webrtc/LICENSE`,
`webrtc/PATENTS`, and `webrtc/common_audio/third_party/{ooura,spl_sqrt_floor}/LICENSE`)
and [Abseil 20240722.1](https://github.com/abseil/abseil-cpp/releases/tag/20240722.1)
(Apache-2.0; see `abseil-cpp-20240722.1/LICENSE` and `AUTHORS`). The licenses, patent grant,
notices and source copyrights ship alongside those sources. Archive hashes and the linked
source list are in `voice/Tests/EchoBench/build.sh` in the repository.

## zDesk

<https://github.com/andrewtheguy/zdesk>: the byte formats of Apple's Screen Sharing clipboard messages, in
`vnc/Sources/VNCCore/ApplePasteboard.swift`.

```
MIT License

Copyright (c) 2026 Andrew Chen

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## OpenScreens

<https://github.com/burakgon/OpenScreens>: its notes on Apple's Screen Sharing clipboard
(`docs/apple-screen-sharing-notes.md`), read on 2026-11-23 at commit `1d38970`, when the project was under the MIT
licence below. It moved to the GPL on 2026-12-06; nothing from after that is used.

```
MIT License

Copyright (c) 2026 Burak Goncu

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## rootshell-vnc

<https://github.com/kitknox/rootshell-vnc>: the layout of Apple's DisplayInfo2 message, in
`vnc/Sources/VNCCore/DisplayCrop.swift`.

```
MIT License

Copyright (c) 2026 Rootshell LLC, Kit Knox

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## FluidAudio

<https://github.com/FluidInference/FluidAudio>, version 0.18.8 (pinned in `voice/Package.resolved`), by the
FluidInference team, under the Apache License 2.0 (<https://www.apache.org/licenses/LICENSE-2.0>). Swift Package
Manager fetches it when the voice app is built and links it into the app; no file of it is in this gem. It is built
without its optional traits, so its NeMo text-processing engine, text-to-speech and diarization are not linked. Its
own third-party notices (including fastcluster, BSD) are in its `ThirdPartyLicenses` folder.

## Parakeet Ultra

The speech model the voice app downloads on first start, from
<https://huggingface.co/FluidInference/parakeet-ultra-coreml>: a Core ML build by FluidInference of
[moondream/parakeet-ultra](https://huggingface.co/moondream/parakeet-ultra), Moondream's post-training of NVIDIA's
[parakeet-tdt-0.6b-v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3). Licensed under Creative Commons
Attribution 4.0 (<https://creativecommons.org/licenses/by/4.0/>). The model is not part of this gem and is used
unmodified.
