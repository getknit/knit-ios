// The requests of people who added us (ADR 2026-11.a25p), apart so `AccessibilityID` stays under the lint's length.
extension AccessibilityID {
    /// The Dismiss of someone who added us, `request_dismiss_<node id>`. Android dismisses from the row's menu, with no tag.
    public static func requestDismiss(_ conversationId: String) -> String {
        "request_dismiss_\(conversationId)"
    }
}
