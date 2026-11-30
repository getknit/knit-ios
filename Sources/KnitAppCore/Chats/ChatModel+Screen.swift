// A thread coming on and off the screen, apart from `ChatModel.swift` only to keep its body under the lint's length.
extension ChatModel {
    /// The thread came on screen. In the room, under `-demoScene trailer`, it then follows the director's composer
    /// until it leaves the screen (ADR 2026-10.g3k9).
    public func appear() async {
        await location?.resume()
        await session.show(conversationId)
        if let director = session.director, state.isRoom {
            await follow(director)
        }
    }

    /// Raises `director`'s curtain and does in the composer what it does: the words it types, and Send.
    func follow(_ director: DemoDirector) async {
        director.curtain()
        for await step in director.composer {
            switch step {
            case .draft(let words):
                draft = words
            case .send:
                await send()
            }
        }
    }

    /// The thread left the screen.
    public func disappear() {
        session.hide(conversationId)
        // A recording is kept for the composer's next visit, and a note playing here stops (`ChatViewModel.onCleared`).
        voice?.leave()
        session.voiceNotes?.playback.stop()
        linkComposer?.leave()
        location?.pause()
    }
}
