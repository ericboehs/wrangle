# Whose camera prompt? (Prediction, not a test)

**Use Launch Services.** A separate signature is necessary for a stable identity, but doesn’t
by itself make the child the app macOS holds responsible for asking.

- Voice → Ruby → `Process`/`spawn` of `Contents/MacOS/PhonePreview` with pipes: expect **Wrangle Voice**
  to remain responsible, like Terminal for a tool it starts. Don’t rely on seeing a prompt: Voice lacks
  the camera usage string and entitlement; access may fail or the process may be killed instead.
  It’s the launch relationship, not the pipes, that matters.
- Voice → Launch Services → a new, independently signed **Wrangle Phone.app**: expect **Wrangle Phone**
  in the prompt and Privacy & Security. Apple documents responsibility for helpers [1], not a guarantee
  for this exact camera/launch combination. AVFoundation can ask before starting capture [2].
- `IosPreview` already verifies the bundle and uses `open -n … --args`. `PhonePreview/App.swift`
  checks its signature (`USBFrames.signedLaunch`), checks USB, then calls `requestAccess(.video)`.
  The bundle has the camera entitlement and usage string. Leave both out of Voice.

## Transport to try

Have signed Voice launch the verified app by URL via `NSWorkspace` with a new instance [3]. Keep the
Voice–Ruby pipes. For Phone, pass only a rendezvous path as an argument, not commands or secrets.
Voice owns a fresh 0700 directory and one Unix-domain socket (0600); no TCP listener. Verify both
peers using kernel peer audit tokens and Security code requirements (expected signing identity AND
bundle ID), bind to the launched instance, then close the listener and unlink. No trust in path, PID
alone or caller-supplied identity. Stop on disconnect; review the channel separately before enabling it.

## VM gate, not done

Use signed stand-ins with the real entitlements and bundle layout, no USB or gestures. From fresh
privacy state for each launch, request video permission only, never start capture. Record prompt name,
usage text, grant/deny behavior and Camera settings owner; repeat after relaunch and with Voice denied.
Use saved frames to test IPC. Reject any design needing Voice camera access or accepting an unrelated peer.

[1] [Apple TN3179, responsible code (local network analogy)](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
[2] [Apple, requesting capture authorization](https://developer.apple.com/documentation/avfoundation/requesting-authorization-to-capture-and-save-media)
[3] [Apple, new application instance](https://developer.apple.com/documentation/appkit/nsworkspace/openconfiguration/createsnewapplicationinstance) and [arguments](https://developer.apple.com/documentation/appkit/nsworkspace/openconfiguration/arguments)
