import KnitStore

// What a session hands a thread for Send Your Location (ADR 2026-11.6rgb, P3).
extension AppSession {
    /// A composer for thread `conversationId`'s location, which keeps the disclosure's answer in the preferences, or `nil`
    /// in a build that sends no location (``LocationSharing``).
    ///
    /// Nearby's disclosure is its own: the room's post goes unencrypted to everyone in range and stays on their phones for
    /// hours, so a yes given for a DM or a group never stands for it. A yes given in Nearby covers DMs and groups, whose
    /// reach is narrower. Android keeps one answer for both.
    func locationComposer(in conversationId: String) -> LocationComposer? {
        guard let location else {
            return nil
        }
        let preferences = preferences
        let room = conversationId == Conversations.nearby
        return LocationComposer(
            sharing: location,
            consented: { preferences.locationRoomConsented || (!room && preferences.locationConsented) },
            consent: {
                if room {
                    preferences.locationRoomConsented = true
                } else {
                    preferences.locationConsented = true
                }
            }
        )
    }
}
