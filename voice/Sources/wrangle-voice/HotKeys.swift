import Carbon.HIToolbox
import Foundation

@MainActor
final class HotKeys {
    private var talk, escape, modifiedEscape, yes: EventHotKeyRef?
    private var heldModifiers: UInt32 = 0
    private var down = false
    var change: (Bool) -> Void = { _ in }
    var cancel: () -> Void = {}
    var confirm: () -> Void = {}

    private static func parse(_ chord: String) -> (key: Int, modifiers: UInt32)? {
        let keys = ["a":0, "s":1, "d":2, "f":3, "h":4, "g":5, "z":6, "x":7, "c":8, "v":9, "b":11,
                    "q":12, "w":13, "e":14, "r":15, "y":16, "t":17, "1":18, "2":19, "3":20, "4":21,
                    "6":22, "5":23, "9":25, "7":26, "8":28, "0":29, "o":31, "u":32, "i":34, "p":35,
                    "return":36, "l":37, "j":38, "k":40, "n":45, "m":46, "tab":48, "space":49]
        let modifiers = ["ctrl":controlKey, "control":controlKey, "option":optionKey, "alt":optionKey,
                         "cmd":cmdKey, "command":cmdKey, "shift":shiftKey]
        let parts = chord.lowercased().components(separatedBy: "+")
        let mods = parts.dropLast().compactMap { modifiers[$0] }
        guard let key = keys[parts.last ?? ""], mods.count == parts.count - 1 else { return nil }
        return (key, UInt32(mods.reduce(0, |)))
    }

    func install(_ chord: String) throws {
        guard let (key, held) = Self.parse(chord) else { throw Problem("Invalid shortcut: \(chord)") }

        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x57525643 else { return OSStatus(eventNotHandledErr) }
            let hotKeys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let number = id.id
            MainActor.assumeIsolated {
                if number == 2 {
                    if pressed { hotKeys.cancel() }
                } else if number == 3 {
                    if pressed { hotKeys.confirm() }
                } else if hotKeys.down != pressed {
                    hotKeys.down = pressed
                    hotKeys.change(pressed)
                }
            }
            return noErr
        }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), nil)
        heldModifiers = held
        guard status == noErr, RegisterEventHotKey(UInt32(key), heldModifiers,
            EventHotKeyID(signature: 0x57525643, id: 1), GetApplicationEventTarget(), 0, &talk) == noErr
        else { throw Problem("Cannot register \(chord). Quit and try another --key.") }
    }

    /// The shortcut for yes, taken only while a question is up. False: another app has it.
    func enableYes(_ enabled: Bool, _ chord: String) -> Bool {
        if !enabled {
            if let yes { UnregisterEventHotKey(yes) }
            yes = nil
        } else if yes == nil, let (key, held) = Self.parse(chord) {
            guard RegisterEventHotKey(UInt32(key), held, EventHotKeyID(signature: 0x57525643, id: 3),
                                      GetApplicationEventTarget(), 0, &yes) == noErr else { yes = nil; return false }
        }
        return yes != nil
    }

    func enableEscape(_ enabled: Bool) throws {
        if let escape, !enabled {
            UnregisterEventHotKey(escape)
            self.escape = nil
            if let modifiedEscape { UnregisterEventHotKey(modifiedEscape) }
            self.modifiedEscape = nil
        } else if escape == nil && enabled {
            guard RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x57525643, id: 2),
                                      GetApplicationEventTarget(), 0, &escape) == noErr else {
                throw Problem("Escape is unavailable; request cancelled.")
            }
            // While speaking the user is still holding the shortcut's modifiers.
            if heldModifiers != 0 {
                RegisterEventHotKey(UInt32(kVK_Escape), heldModifiers, EventHotKeyID(signature: 0x57525643, id: 2),
                                    GetApplicationEventTarget(), 0, &modifiedEscape)
            }
        }
    }
}
