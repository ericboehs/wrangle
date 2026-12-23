import ApplicationServices

// Stands in for macOS accessibility in test/long_list_test.rb: these shadow the system's functions.
struct MadeUp: Hashable {
    let element: AXUIElement
    static func == (one: MadeUp, two: MadeUp) -> Bool { CFEqual(one.element, two.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}
var answers: [MadeUp: [String: Any]] = [:]
var errors: [MadeUp: [String: AXError]] = [:]

func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ name: CFString,
                                   _ value: UnsafeMutablePointer<CFTypeRef?>) -> AXError {
    let key = MadeUp(element: element)
    if let error = errors[key]?[name as String] { return error }
    guard let answer = answers[key]?[name as String] else { return .attributeUnsupported }
    value.pointee = answer as CFTypeRef
    return .success
}
func AXUIElementCopyAttributeValues(_ element: AXUIElement, _ name: CFString, _ index: CFIndex, _ count: CFIndex,
                                    _ values: UnsafeMutablePointer<CFArray?>) -> AXError {
    let all = answers[MadeUp(element: element)]?[name as String] as? [AXUIElement] ?? []
    guard index < all.count else { return .illegalArgument }
    values.pointee = Array(all[index..<min(index + count, all.count)]) as CFArray
    return .success
}
func AXUIElementGetAttributeValueCount(_ element: AXUIElement, _ name: CFString,
                                       _ count: UnsafeMutablePointer<CFIndex>) -> AXError {
    count.pointee = (answers[MadeUp(element: element)]?[name as String] as? [AXUIElement] ?? []).count
    return .success
}
func AXUIElementIsAttributeSettable(_ element: AXUIElement, _ name: CFString,
                                    _ settable: UnsafeMutablePointer<DarwinBoolean>) -> AXError {
    .attributeUnsupported
}
func AXUIElementCopyActionNames(_ element: AXUIElement, _ names: UnsafeMutablePointer<CFArray?>) -> AXError {
    let key = MadeUp(element: element)
    if let error = errors[key]?["actions"] { return error }
    names.pointee = (answers[key]?["actions"] as? [String] ?? []) as CFArray
    return .success
}
func AXUIElementPerformAction(_ element: AXUIElement, _ name: CFString) -> AXError { fatalError("acted") }
func AXUIElementSetAttributeValue(_ element: AXUIElement, _ name: CFString, _ value: CFTypeRef) -> AXError {
    fatalError("acted")
}
