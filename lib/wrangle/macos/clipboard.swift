// Puts a secret on the clipboard without it passing through an argument list, a log, or a model.
//
// Usage: clipboard <seconds>, with the value on stdin. The value is marked concealed and transient
// (the nspasteboard.org conventions), so clipboard managers neither show nor keep it. The process
// then waits and clears the clipboard after <seconds>, unless something else has been copied since.
import AppKit
import Foundation

let arguments = CommandLine.arguments
let seconds = arguments.count > 1 ? max(0, Double(arguments[1]) ?? 60) : 60
let data = FileHandle.standardInput.readDataToEndOfFile()
guard let value = String(data: data, encoding: .utf8), !value.isEmpty else {
    FileHandle.standardError.write("clipboard: nothing on stdin\n".data(using: .utf8)!)
    exit(1)
}

let board = NSPasteboard.general
board.clearContents()
let item = NSPasteboardItem()
item.setString(value, forType: .string)
item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
guard board.writeObjects([item]) else {
    FileHandle.standardError.write("clipboard: write refused\n".data(using: .utf8)!)
    exit(1)
}
let written = board.changeCount
print("copied")
fflush(stdout)
if seconds > 0 {
    Thread.sleep(forTimeInterval: seconds)
    if board.changeCount == written { board.clearContents() }
}
