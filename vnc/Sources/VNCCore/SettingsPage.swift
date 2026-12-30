import Foundation

/// Only installed panes and fixed anchors, never a URL supplied by the request.
public enum SettingsPage: String, Sendable {
    case display, bluetooth, sound, wifi, network, vpn, battery, general, about, update, storage
    case accessibility, appearance, controlCenter, desktop, screenSaver, wallpaper, notifications, focus
    case screenTime, lockScreen, privacy, recording, accessibilityPrivacy, microphone, touchID, users
    case accounts, keyboard, mouse, trackpad, printers, date, language, login, sharing, timeMachine

    private var pane: (String, String) {
        switch self {
        case .display: ("DisplaysExt", "com.apple.Displays-Settings.extension")
        case .bluetooth: ("Bluetooth", "com.apple.BluetoothSettings")
        case .sound: ("Sound", "com.apple.Sound-Settings.extension")
        case .wifi: ("Wi-Fi", "com.apple.wifi-settings-extension")
        case .network: ("Network", "com.apple.Network-Settings.extension")
        case .vpn: ("VPN", "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension")
        case .battery: ("PowerPreferences", "com.apple.Battery-Settings.extension")
        case .general: ("GeneralSettings", "com.apple.systempreferences.GeneralSettings")
        case .about: ("AboutExtension", "com.apple.SystemProfiler.AboutExtension")
        case .update: ("SoftwareUpdateSettingsExtension", "com.apple.Software-Update-Settings.extension")
        case .storage: ("Storage", "com.apple.settings.Storage")
        case .accessibility: ("AccessibilitySettingsExtension", "com.apple.Accessibility-Settings.extension")
        case .appearance: ("Appearance", "com.apple.Appearance-Settings.extension")
        case .controlCenter: ("ControlCenterSettings", "com.apple.ControlCenter-Settings.extension")
        case .desktop: ("DesktopSettings", "com.apple.Desktop-Settings.extension")
        case .screenSaver, .wallpaper: ("Wallpaper", "com.apple.Wallpaper-Settings.extension")
        case .notifications: ("NotificationsSettings", "com.apple.Notifications-Settings.extension")
        case .focus: ("FocusSettingsExtension", "com.apple.Focus-Settings.extension")
        case .screenTime: ("ScreenTimePreferencesExtension", "com.apple.Screen-Time-Settings.extension")
        case .lockScreen: ("LockScreen", "com.apple.Lock-Screen-Settings.extension")
        case .privacy, .recording, .accessibilityPrivacy, .microphone:
            ("SecurityPrivacyExtension", "com.apple.settings.PrivacySecurity.extension")
        case .touchID: ("Touch ID & Password", "com.apple.Touch-ID-Settings.extension")
        case .users: ("UsersGroups", "com.apple.Users-Groups-Settings.extension")
        case .accounts: ("InternetAccountsSettingsExtension", "com.apple.Internet-Accounts-Settings.extension")
        case .keyboard: ("KeyboardSettings", "com.apple.Keyboard-Settings.extension")
        case .mouse: ("MouseExtension", "com.apple.Mouse-Settings.extension")
        case .trackpad: ("TrackpadExtension", "com.apple.Trackpad-Settings.extension")
        case .printers: ("PrinterScannerSettings", "com.apple.Print-Scan-Settings.extension")
        case .date: ("DateAndTime Extension", "com.apple.Date-Time-Settings.extension")
        case .language: ("Localization", "com.apple.Localization-Settings.extension")
        case .login: ("LoginItems", "com.apple.LoginItems-Settings.extension")
        case .sharing: ("Sharing", "com.apple.Sharing-Settings.extension")
        case .timeMachine: ("TimeMachineSettings", "com.apple.Time-Machine-Settings.extension")
        }
    }

    private var anchor: String {
        switch self {
        case .recording: "?Privacy_ScreenCapture"
        case .accessibilityPrivacy: "?Privacy_Accessibility"
        case .microphone: "?Privacy_Microphone"
        case .screenSaver: "?ScreenSaver"
        default: ""
        }
    }

    public var installedURL: URL? {
        let (name, id) = pane
        guard Bundle(path: "/System/Library/ExtensionKit/Extensions/\(name).appex")?.bundleIdentifier == id else { return nil }
        return URL(string: "x-apple.systempreferences:\(id)\(anchor)")
    }
}
