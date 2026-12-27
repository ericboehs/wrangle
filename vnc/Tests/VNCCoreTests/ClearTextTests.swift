import Testing
import VNCCore

@Test func clearOnlyOrdinaryEditableText() {
    for role in ["AXTextArea", "AXTextField", "AXOutline", "AXList", "AXTable", "AXWebArea", "AXComboBox"] {
        let ok = FocusGuard.canClear(role: role, editable: true, password: false, bundle: "com.apple.Notes")
        #expect(ok == (role == "AXTextArea" || role == "AXTextField"))
    }
    for app in ["com.apple.mail", "com.apple.finder", "com.apple.iChat", nil] {
        #expect(!FocusGuard.canClear(role: "AXTextField", editable: true, password: false, bundle: app))
    }
    #expect(!FocusGuard.canClear(role: "AXTextField", editable: false, password: false, bundle: "com.apple.Notes"))
    #expect(!FocusGuard.canClear(role: "AXTextField", editable: true, password: true, bundle: "com.apple.Notes"))
}
