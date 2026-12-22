import Foundation

/// 16-bit mono PCM WAV of samples in -1...1.
public func wav(_ samples: [Float], rate: Int = 16_000) -> Data {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let bytes = UInt32(samples.count * 2)
    data.append(contentsOf: Array("RIFF".utf8)); put(36 + bytes)
    data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
    put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); put(bytes)
    for sample in samples { put(Int16(max(-1, min(1, sample)) * Float(Int16.max))) }
    return data
}

/// Saves one recording and what each recognizer heard, readable only by this user: `NAME.wav` and `NAME.json`.
public func keep(_ samples: [Float], heard: [String: String], in dir: URL, name: String) throws {
    let files = FileManager.default
    try files.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    let json = try JSONSerialization.data(withJSONObject: heard, options: [.prettyPrinted, .sortedKeys])
    for (file, contents) in [("\(name).wav", wav(samples)), ("\(name).json", json)] {
        let path = dir.appendingPathComponent(file).path
        // Created 0600 before any byte is written, so a recording is never readable by others even briefly.
        guard files.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = FileHandle(forWritingAtPath: path) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? handle.close() }
        try handle.write(contentsOf: contents)
    }
}
