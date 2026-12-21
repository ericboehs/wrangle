// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Foundation

/// What the core can refuse, each with the one line the sheet shows. `message` is deliberately
/// plain: it is drawn on the phone, not parsed.
public enum RFBError: Error, Equatable, CustomStringConvertible {
    /// The server's greeting names a version below 3.8 (3.3's None-as-1 is a different protocol).
    case version(String)
    /// The server offered only security types this client does not do. There is no prompt and no
    /// downgrade: a worker display is `-SecurityTypes None` behind the signed ticket, and anything
    /// else is a display someone else configured.
    case security([UInt8])
    case securityResult(UInt32)
    case protocolError(String)
    /// The Mac refused the login (Apple DH, type 30), with the reason it sent: a wrong user name or
    /// password, or Apple's lockout after too many.
    case authFailed(String)
    // wrangle: type 2 was refused by the server, with its reason string (if any).
    case vncAuthFailed(String)
    /// A macOS user name or password longer than type 30's 63-byte field.
    case credentialTooLong
    /// The peer closed, or the transport failed.
    case closed
    /// The server sent something the client cannot decode (an encoding it did not ask for).
    case unexpected(String)
    case desktopTooBig(width: Int, height: Int, mac: Bool)

    public var description: String {
        switch self {
        case let .version(v): return "This desktop speaks RFB \(v); Botsun needs 3.8."
        case let .security(types):
            let names = types.map { RFBClient.securityName($0) }.joined(separator: ", ")
            return
                "This desktop asks for \(names.isEmpty ? "no known security type" : names). Botsun's viewer only opens a desktop with no password."
        case let .securityResult(code): return "This desktop refused the connection (\(code))."
        case let .vncAuthFailed(reason): // wrangle: type 2
            let said = reason.trimmingCharacters(
                in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            return said.isEmpty ? "VNC password rejected" : "VNC password rejected: \(said)"
        case let .authFailed(reason):
            let said = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Wrong Mac user name or password.\(said.isEmpty ? "" : " The Mac said: \(said)")"
        case .credentialTooLong: return "That Mac user name or password is too long (63 bytes at most)."
        case let .protocolError(what): return "This desktop sent something Botsun could not read: \(what)."
        case .closed: return "The desktop connection closed."
        case let .unexpected(what): return "This desktop sent an encoding Botsun does not ask for: \(what)."
        case let .desktopTooBig(width, height, mac):
            guard mac else {
                return "This desktop is \(width)×\(height), larger than Botsun can show for a desk."
            }
            return
                "This desktop is \(width)×\(height), more than this device can hold. Turn off a display or mirror it, then Try Again."
        }
    }
}
