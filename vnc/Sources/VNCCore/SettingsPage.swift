import Foundation

/// Only pane identifiers, never arbitrary URLs or anchors supplied by a request.
public enum SettingsPage: String, Sendable {
    case display, bluetooth, sound, wifi

    public var installedURL: URL? {
        let (name, id) = switch self {
        case .display: ("DisplaysExt", "com.apple.Displays-Settings.extension")
        case .bluetooth: ("Bluetooth", "com.apple.BluetoothSettings")
        case .sound: ("Sound", "com.apple.Sound-Settings.extension")
        case .wifi: ("Wi-Fi", "com.apple.wifi-settings-extension")
        }
        guard Bundle(path: "/System/Library/ExtensionKit/Extensions/\(name).appex")?.bundleIdentifier == id else { return nil }
        return URL(string: "x-apple.systempreferences:\(id)")
    }
}
