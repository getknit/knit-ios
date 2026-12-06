public import KnitMesh
public import KnitStore
public import KnitWire
public import Observation

/// The app's one view of the mesh: what it is doing now, and the actions every screen takes (`MeshManager` as the
/// Android view models see it). The view models read state here and messages from the stores; the stores stay the
/// source of truth.
///
/// ``revision`` moves whenever the stores may hold something new, from a mesh event or an action taken here, so a
/// view model rebuilds only then. Everything runs on the main actor, and the mesh is an actor of its own.
@preconcurrency
@MainActor
@Observable
public final class AppSession {
    /// This device's identity.
    public let identity: OwnIdentity
    /// The repositories the mesh writes.
    public let stores: MeshStores
    /// What the radio last said, or `nil` before it has said anything.
    public private(set) var radioState: RadioState?
    /// The peers linked now.
    public private(set) var neighbors: [Neighbor] = []
    /// Who is typing where, as the mesh last said: each thread someone is typing in, with their node ids. Like the links,
    /// it moves no ``revision``: the screens lay it over what they read.
    public private(set) var typing: [String: [NodeId]] = [:]
    /// How far each photo streaming in has got, while a thread waits on one (``sampleArrivals()``). Like the links, it
    /// moves no ``revision``.
    public let arrivals = PhotoArrivals()
    /// Whether the mesh runs: false before the first start, and after Settings' Stop.
    public private(set) var isRunning = false
    /// Moves whenever messages, peers, conversations or our own profile may have changed.
    public internal(set) var revision = 0
    /// Whether the app is in front, which the app keeps current from its scene phase through ``setActive(_:)``.
    public internal(set) var isActive = true
    /// Hears every mesh event once the session has handled it: a debug build's bridge reports them to every connection.
    /// The mesh has one stream of events, and the session is its consumer.
    @ObservationIgnored public var eventTap: (@Sendable (MeshEvent) -> Void)?
    /// What plays `-demoScene trailer`, whose composer the room follows (ADR 2026-10.g3k9); `nil` outside that demo.
    @ObservationIgnored public var director: DemoDirector?
    /// Whether someone else's abusive words and explicit photos hide: the Content filtering toggle, on until it is turned
    /// off (ADR 2026-10.rpmq, ADR 2026-10.e4kz). It governs only what we are shown; what we send is checked either way,
    /// and every message is screened as it arrives, so turning it back on hides what came while it was off.
    public var filtersContent: Bool {
        didSet {
            preferences.filtersContent = filtersContent
            revision += 1
        }
    }
    /// Whether the composer fetches a card for a link it holds, over the Internet, where the site sees this phone's address
    /// (ADR 2026-11.hcvg): off until it is turned on, and only a build with link previews offers it.
    public var sendsLinkPreviews: Bool {
        didSet {
            preferences.linkPreviews = sendsLinkPreviews
        }
    }
    /// What a message's words are checked with, sent or received; `nil` checks nothing.
    @ObservationIgnored public let textScreening: TextScreening?
    /// What people's names, statuses and group names are screened with (knit-next ADR 2026-11.y4pc): someone else's,
    /// where it is drawn while the content filter is on, and ours, when it is set, whatever the filter says. `nil`
    /// screens nothing.
    @ObservationIgnored public let names: ShownNames?
    /// Reads a photo's upright size from its bytes without decoding it, or `nil` for bytes that are no photo. Without
    /// it no size is read, and a thread holds a photo's place at a square until the photo decodes.
    @ObservationIgnored let photoDimensions: (@Sendable ([UInt8]) -> PhotoDimensions?)?
    /// What records, plays and reads voice notes, or `nil` in a session without them, as in most tests: the app has them in
    /// every build (``VoiceNotes``, ADR 2026-11.9847).
    @ObservationIgnored public let voiceNotes: VoiceNotes?
    /// Link previews, or `nil` in a session without them: the sample chats, whose banner says nothing reaches anyone, and
    /// most tests. The app's live session has them in every build (``LinkPreviews``, ADR 2026-11.hcvg, ADR 2026-11.j45a).
    @ObservationIgnored public let linkPreviews: LinkPreviews?
    /// The link-preview cards opened so far, which a thread draws; `nil` in a build without link previews.
    public let linkCards: LinkCards?
    /// What reads this phone's position for Send Your Location, or `nil` in a session that sends none: a demo without
    /// `-demoLocation`, and most tests. The app has it in every build (``LocationSharing``, ADR 2026-11.j45a).
    @ObservationIgnored public let location: LocationSharing?
    /// The wall clock a stranger's name clash fades by (``LabelFade``, knit-next ADR 2026-10.k8ge), or `nil` for a session
    /// whose clashes never fade, as one built without a `LabelFade` keeps the old forever-universe there. The app always
    /// passes one.
    @ObservationIgnored let now: (@Sendable () -> Int64)?

    @ObservationIgnored let mesh: any MeshService
    @ObservationIgnored let notifier: (any Notifier)?
    @ObservationIgnored let preferences: any AppPreferences
    /// The thread on screen, if any; internal only for `AppSession+Reading`.
    @ObservationIgnored var visible: String?
    /// What Knit's icon shows, or `nil` before the session first set it; internal only for `AppSession+Reading`.
    @ObservationIgnored var badge: Int?
    @ObservationIgnored private var listening = false
    /// How many of the mesh's events ``listen()`` has handled, notifications posted among them.
    @ObservationIgnored private var eventsHandled = 0
    @ObservationIgnored private var cachedDirectory = Cached<Int, Directory>()

    /// A session over `mesh` and the stores it writes, posting notifications through `notifier`, screening words with
    /// `textScreening` and names with `names`, reading photos' sizes with `photoDimensions`, recording, playing and
    /// reading voice notes with `voiceNotes`, drawing link previews' cards with `linkPreviews`, reading the position Send
    /// Your Location sends with `location`, keeping the content filter's toggle in `preferences`, and letting a stranger's
    /// name clash fade by the wall clock `now`.
    @preconcurrency
    public init(
        identity: OwnIdentity, stores: MeshStores, mesh: any MeshService,
        notifier: (any Notifier)? = nil,
        textScreening: TextScreening? = nil,
        names: ShownNames? = nil,
        photoDimensions: (@Sendable ([UInt8]) -> PhotoDimensions?)? = nil,
        voiceNotes: VoiceNotes? = nil,
        linkPreviews: LinkPreviews? = nil,
        location: LocationSharing? = nil,
        preferences: any AppPreferences = MemoryPreferences(),
        now: (@Sendable () -> Int64)? = nil
    ) {
        self.identity = identity
        self.stores = stores
        self.mesh = mesh
        self.notifier = notifier
        self.textScreening = textScreening
        self.names = names
        self.photoDimensions = photoDimensions
        self.voiceNotes = voiceNotes
        self.linkPreviews = linkPreviews
        self.location = location
        let blobs = stores.blobs
        linkCards = linkPreviews.map { _ in LinkCards { blobs.bytes(of: $0) } }
        self.preferences = preferences
        self.now = now
        filtersContent = preferences.filtersContent
        sendsLinkPreviews = preferences.linkPreviews
    }

    /// Everyone this device knows, labelled, as of the current revision (``buildDirectory()``).
    public var directory: Directory {
        cachedDirectory.value(for: revision) { buildDirectory() }
    }

    /// The threads, and which are requests, as of the current revision.
    public func threads() -> ThreadTable {
        let known = directory
        return ThreadTable(stores: stores, me: identity.nodeId, verified: known.verified, blocked: known.blocked)
    }

    // MARK: Running

    /// Hands on what the mesh does until the calling task is cancelled. Call it once, from the app's root task.
    public func listen() async {
        guard !listening else {
            return
        }
        listening = true
        radioState = await mesh.radioState
        isRunning = await mesh.isRunning
        await screenWaiting()
        syncBadge()
        // Read beside the mesh, not before it: the first launch of a build that keeps sizes reads every photo held, and the
        // first that reads voice notes every note.
        async let read: Void = readHeldAttachments()
        // A stranger crosses a week of silence on the calendar, with no event to say so (ADR 2026-11.58yk).
        let fading = Task { await judgeLabelFadeHourly() }
        defer { fading.cancel() }
        for await event in mesh.events {
            await handle(event)
            eventsHandled += 1
            eventTap?(event)
        }
        await read
    }

    /// Starts the mesh and its radio. On a first run this is what asks for Bluetooth.
    public func start() async {
        await mesh.start()
        isRunning = await mesh.isRunning
    }

    /// Stops the mesh: every link closes, and what the user writes waits in custody.
    public func stop() async {
        await mesh.stop()
        isRunning = await mesh.isRunning
    }

    /// One thing the mesh did. A notification it calls for is posted before the next event is heard, so they keep
    /// their order. Someone else's words are screened first, so neither the thread nor the notification shows them
    /// before the content filter has.
    func handle(_ event: MeshEvent) async {
        switch event {
        case .received(var message, let isRequest):
            if message.moderation == .waiting || message.quoteAwaitsScreening {
                message = await screen(message)
            }
            // A message into the thread being read is read as it lands, as Android's window stamps it (ADR 2026-10.frmj).
            if isReading(message.conversationId) {
                stores.messages.markRead(in: message.conversationId)
            }
            revision += 1
            await notify(message, isRequest: isRequest)
            syncBadge()
            await describeVoice(carriedBy: message)
        case .attachmentArrived(let hash):
            // Read first, so the thread that redraws for it holds the photo's place at its shape, or shows the note's length.
            await readArrival(hash)
            revision += 1
            // The row now draws the photo, so the full ring held for the gap has done its job.
            arrivals.byHash[hash] = nil
        case .delivered, .sent, .reacted:
            revision += 1
        case .contactRequested(let peer):
            // Someone added us and waits to be added back: a request, counted in the one requests notification, unless
            // it no longer waits by the time the event is heard. The engine announces each add once, so a re-send never
            // alerts again (ADR 2026-11.a25p).
            revision += 1
            let requests = threads().requests
            if requests.contains(where: { ExactKey($0.id) == ExactKey(peer.string) }) {
                await notifier?.post(NotificationPolicy.requests(pending: requests.count))
            }
        case .peerUpdated, .groupChanged:
            // A profile's device tag can block someone, and a group can lose us: either can take a thread off the list.
            revision += 1
            syncBadge()
        case .peersHeard(let heard):
            // A stamp only ever moves forward, so it can bring a faded clash back and never fade one: only a stranger the
            // labels let go can read differently now (ADR 2026-11.58yk).
            if !directory.stale.isDisjoint(with: heard) {
                revision += 1
            }
        case .trimmed:
            await noteTrimmed()
        case .neighborsChanged(let linked):
            neighbors = linked
        case .typing(let picture):
            typing = picture
        case .radioChanged(let state):
            radioState = state
        }
    }

    // MARK: Actions

    /// Makes a group with `others`, or opens the one they already share. Answers it, or `nil` for a pick the mesh
    /// refuses.
    @discardableResult
    public func createGroup(with others: [NodeId]) async -> GroupRecord? {
        let group = await mesh.createGroup(with: others)
        revision += 1
        return group
    }

    /// Renames a group, and tells its members. Answers it, or `nil` for a blank name or a group we are not in.
    @discardableResult
    public func renameGroup(_ groupId: String, to name: String) async -> GroupRecord? {
        let group = await mesh.renameGroup(groupId, to: name)
        revision += 1
        return group
    }

    /// Sets a group's photo, a JPEG, and tells its members (ADR 2026-11.ra3t). Answers the group, or `nil` when the engine
    /// refused it: a group we left or that is still a request, or bytes that are no JPEG or over 1 MiB.
    @discardableResult
    public func setGroupPhoto(_ groupId: String, jpeg: [UInt8]) async -> GroupRecord? {
        let group = await mesh.setGroupPhoto(groupId, jpeg: jpeg)
        revision += 1
        return group
    }

    /// Leaves a group: its members hear of it, and its thread and notifications go. Answers whether we were in it.
    @discardableResult
    public func leaveGroup(_ groupId: String) async -> Bool {
        let left = await mesh.leaveGroup(groupId)
        revision += 1
        syncBadge()
        await notifier?.withdraw(threadId: groupId)
        return left
    }

    /// Deletes one message from this iPhone (ADR 2026-10.u7cq). Nobody is told, and one of ours already sent still
    /// arrives. Answers whether it was there to delete.
    @discardableResult
    public func deleteMessage(_ id: String) async -> Bool {
        let deleted = await mesh.deleteMessage(id)
        revision += 1
        syncBadge()
        return deleted
    }

    /// Deletes a whole thread from this iPhone (ADR 2026-10.u7cq): a DM or a group leaves the list until its next
    /// message, and the Nearby room empties and stays. Its notification goes, and the requests notification once none
    /// is left. Nobody is told, and a group keeps us as a member. Answers whether there was anything to delete.
    @discardableResult
    public func deleteChat(_ conversationId: String) async -> Bool {
        let deleted = await mesh.deleteChat(conversationId)
        revision += 1
        syncBadge()
        await notifier?.withdraw(threadId: conversationId)
        if threads().requests.isEmpty {
            await notifier?.withdraw(threadId: NotificationPolicy.requestsThread)
        }
        return deleted
    }

    /// Reacts to a message with `emoji`, or takes our reaction back when it is the one we hold (ADR 2026-10.ehe6). The
    /// reaction travels unencrypted, as the thread's encryption sheet says. Answers whether anything changed.
    @discardableResult
    public func react(to messageId: String, with emoji: String) async -> Bool {
        let reacted = await mesh.react(to: messageId, with: emoji) != nil
        revision += 1
        return reacted
    }

    /// Tells `conversationId` that the user is typing, as each keystroke in its composer does, while Knit is in front
    /// (`ChatViewModel.onUserTyping`). The mesh lets one cue a thread through every 8 s. Answers whether one went out.
    @discardableResult
    public func noteTyping(in conversationId: String) async -> Bool {
        guard isActive else {
            return false
        }
        return await mesh.noteTyping(in: conversationId)
    }

    /// Blocks a person (ADR 2026-10.5wgg): their DM, their requests and what they wrote leave every screen, and the
    /// notifications of their DM, and of requests once none is left, go. They are not told. Never ourselves.
    public func block(_ peer: NodeId) async {
        guard peer != identity.nodeId else {
            return
        }
        await mesh.block(peer)
        revision += 1
        syncBadge()
        await notifier?.withdraw(threadId: peer.string)
        if threads().requests.isEmpty {
            await notifier?.withdraw(threadId: NotificationPolicy.requestsThread)
        }
    }

    /// Unblocks a person: what they wrote before the block shows again. A DM or room post sent during it never does; a
    /// group message our custody still holds can, at the next start (ADR 2026-10.5wgg).
    public func unblock(_ peer: NodeId) async {
        await mesh.unblock(peer)
        revision += 1
        syncBadge()
    }

    /// Changes our profile and floods it.
    public func updateProfile(name: String, status: String, openToChat: Bool) async {
        await mesh.updateProfile(name: name, status: status, openToChat: openToChat)
        revision += 1
    }

    /// Sets our photo, a JPEG, or clears it with `nil`, and floods the profile that names it.
    public func setAvatar(_ jpeg: [UInt8]?) async {
        await mesh.setAvatar(jpeg)
        revision += 1
    }

    /// What Diagnostics shows now.
    public func diagnostics() async -> MeshDiagnostics {
        await mesh.diagnostics
    }

    private func notify(_ message: MessageRecord, isRequest: Bool) async {
        guard let notifier else {
            return
        }
        let threads = threads()
        let context = NotificationPolicy.Context(
            me: identity.nodeId,
            visibleConversation: isActive ? visible : nil,
            directory: directory,
            pendingRequests: isRequest ? threads.requests.count : 0,
            groupTitle: threads.group(message.conversationId).map { GroupNaming.title(of: $0, me: identity.nodeId, directory: directory) },
            filtersContent: filtersContent
        )
        let notification = NotificationPolicy.notification(for: message, isRequest: isRequest, in: context)
        if let notification {
            await notifier.post(notification)
        }
    }
}

// A background refresh's wait (ADR 2026-11.adrq, G3a), apart from the class only to keep its body inside the lint's length.
extension AppSession {
    /// How often ``handedOn(within:)`` looks again, in milliseconds.
    private static let handOnPollMilliseconds: Int64 = 20

    /// Waits until the session has handled every event the mesh published before this call, a screened message's
    /// notification among them, or until `milliseconds` pass: what a background refresh waits on before it ends, since
    /// iOS may suspend Knit as soon as it does (ADR 2026-11.adrq, G3a).
    public func handedOn(within milliseconds: Int64) async {
        let published = await mesh.eventsPublished
        let deadline = ContinuousClock.now + .milliseconds(milliseconds)
        while eventsHandled < published, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(Self.handOnPollMilliseconds))
        }
    }
}
