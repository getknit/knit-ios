public import KnitCrypto
public import KnitStore
public import KnitWire

/// Every repository the mesh reads and writes, and the store unit they commit in.
///
/// The repositories are fixed once bundled, because ``transactor`` was made over these: a store swapped in later would
/// keep its writes when a unit is undone.
public struct MeshStores: Sendable {
    /// The frames carried for store-and-forward.
    public let custody: any CustodyStore
    /// The pinned peers.
    public let peers: any PeerStore
    /// The message threads.
    public let messages: any MessageStore
    /// The accepted conversations.
    public let conversations: any ConversationStore
    /// The people the user blocked: read on the delivery path only, never by custody or relaying (ADR 2026-10.5wgg).
    public let blocks: any BlockStore
    /// The groups we are in, or left.
    public let groups: any GroupStore
    /// This node's own profile and its clocks.
    public let ownProfile: any OwnProfileStore
    /// The photos held: ours, other people's, and the ones carried for others.
    public let blobs: any BlobStore
    /// The DM ratchet's sessions, our epochs, receive chains and skipped keys (ADR 2026-10.5sk9), which ``RatchetSessions``
    /// alone writes, inside ``transactor``'s units.
    public let ratchet: any RatchetStore
    /// The group form's chains, skipped keys and seed outbox (ADR 2026-10.5sk9, phase P6a1), which ``GroupRatchetSessions``
    /// alone writes, inside ``transactor``'s units. Nothing reads or writes it with the switch off.
    public let groupRatchet: any GroupRatchetStore
    /// Each group's shared spool root, its retired lineage and its two stamps (``GroupRootRecord``,
    /// `docs/SPOOL_PROTOCOL.md` §3.2), read and written inside ``transactor``'s units. Nothing sends, mints or adopts a root
    /// yet; the group scopes' reader (``MeshEngine/groupScopes(now:)``) derives from what it holds.
    public let groupRoots: any GroupRootStore
    /// The presence keys peers handed us over ctl 11 (ADR 2026-11.sv5t), which a DM ratchet open writes inside its own unit
    /// and the presence key feed reads and prunes inside one of its own (``MeshEngine/feedPresenceKeys()``).
    public let presenceKeys: any PresenceKeyStore
    /// The spool stamp miner's spend window and its cache (``SpoolMinerStore``, ADR 2026-11.adrq, G6a), which the spool plane
    /// alone reads and writes, each time inside a unit of its own.
    public let spoolMiner: any SpoolMinerStore
    /// The contact requests of people who added us and the user's dismissals (ADR 2026-11.a25p), read and written by the
    /// engine inside units of its own, and read by the app's Message Requests.
    public let contactRequests: any ContactRequestStore
    /// The intros we owe the people the user added until each session confirms (ADR 2026-11.a25p), which the engine alone
    /// writes.
    public let intros: any IntroStore
    /// The store unit a ratchet change commits in with everything it carries, or not at all (ADR 2026-10.5sk9): the
    /// database itself under the SQL stores, or a ``MemoryTransactor`` over the memory ones.
    public let transactor: any StoreTransactor

    /// Bundles the repositories with the unit they commit in, which must cover every one of them.
    public init(
        custody: any CustodyStore,
        peers: any PeerStore,
        messages: any MessageStore,
        conversations: any ConversationStore,
        blocks: any BlockStore,
        groups: any GroupStore,
        ownProfile: any OwnProfileStore,
        blobs: any BlobStore,
        ratchet: any RatchetStore,
        groupRatchet: any GroupRatchetStore,
        groupRoots: any GroupRootStore,
        presenceKeys: any PresenceKeyStore,
        spoolMiner: any SpoolMinerStore,
        contactRequests: any ContactRequestStore,
        intros: any IntroStore,
        transactor: any StoreTransactor
    ) {
        self.custody = custody
        self.peers = peers
        self.messages = messages
        self.conversations = conversations
        self.blocks = blocks
        self.groups = groups
        self.ownProfile = ownProfile
        self.blobs = blobs
        self.ratchet = ratchet
        self.groupRatchet = groupRatchet
        self.groupRoots = groupRoots
        self.presenceKeys = presenceKeys
        self.spoolMiner = spoolMiner
        self.contactRequests = contactRequests
        self.intros = intros
        self.transactor = transactor
    }

    /// Fresh in-memory repositories under one ``MemoryTransactor``, for the tests and the demo.
    public static func inMemory(ownProfile: OwnProfile = OwnProfile(), custodyLimits: CustodyLimits = CustodyLimits()) -> Self {
        inMemory(ownProfileStore: MemoryOwnProfileStore(ownProfile), custodyLimits: custodyLimits)
    }

    /// Fresh in-memory repositories around `ownProfileStore`, the Linux peer's file or a test's double, under one
    /// ``MemoryTransactor`` that covers it with the rest.
    public static func inMemory(
        ownProfileStore: some OwnProfileStore & Checkpointing,
        custodyLimits: CustodyLimits = CustodyLimits()
    ) -> Self {
        let memoryCustody = MemoryCustodyStore(limits: custodyLimits)
        let memoryPeers = MemoryPeerStore()
        let memoryMessages = MemoryMessageStore()
        let memoryConversations = MemoryConversationStore()
        let memoryBlocks = MemoryBlockStore()
        let memoryGroups = MemoryGroupStore()
        let memoryBlobs = MemoryBlobStore()
        let memoryRatchet = MemoryRatchetStore()
        let memoryGroupRatchet = MemoryGroupRatchetStore()
        let memoryGroupRoots = MemoryGroupRootStore()
        let memoryPresenceKeys = MemoryPresenceKeyStore()
        let memorySpoolMiner = MemorySpoolMinerStore()
        let memoryContactRequests = MemoryContactRequestStore()
        let memoryIntros = MemoryIntroStore()
        let unit = MemoryTransactor(stores: [
            memoryCustody, memoryPeers, memoryMessages, memoryConversations, memoryBlocks, memoryGroups, ownProfileStore, memoryBlobs,
            memoryRatchet, memoryGroupRatchet, memoryGroupRoots, memoryPresenceKeys, memorySpoolMiner, memoryContactRequests,
            memoryIntros,
        ])
        memoryPresenceKeys.commits(in: unit)
        return Self(
            custody: memoryCustody,
            peers: memoryPeers,
            messages: memoryMessages,
            conversations: memoryConversations,
            blocks: memoryBlocks,
            groups: memoryGroups,
            ownProfile: ownProfileStore,
            blobs: memoryBlobs,
            ratchet: memoryRatchet,
            groupRatchet: memoryGroupRatchet,
            groupRoots: memoryGroupRoots,
            presenceKeys: memoryPresenceKeys,
            spoolMiner: memorySpoolMiner,
            contactRequests: memoryContactRequests,
            intros: memoryIntros,
            transactor: unit
        )
    }
}

/// The engine's cadences (`MeshManager` and `MeshService` in knit-next).
public struct MeshConfiguration: Sendable {
    /// The router's tunables.
    public var router: Router.Configuration
    /// How often every linked neighbour gets our digest again, and any keys or ticks it is owed
    /// (`NEIGHBOR_REOFFER_INTERVAL_MS`). A Bluetooth link stays up, so this is its anti-entropy.
    public var reofferMilliseconds: Int64
    /// How often expired custody, parked frames and stale key wants are swept (`FORWARD_SWEEP_INTERVAL_MS`).
    public var sweepMilliseconds: Int64
    /// How often the heal pass re-asks for missing keys and republishes a stale profile (`MeshService`'s
    /// heartbeat).
    public var healMilliseconds: Int64
    /// How old our profile's publish stamp may grow before a republish, inside custody's 24 hours
    /// (`PROFILE_REPUBLISH_MS`).
    public var republishMilliseconds: Int64
    /// How often the stamps of when each peer was last heard are banked to `peers.lastSeenAt`: Android banks them on its
    /// 60 s metrics tick (`METRICS_LOG_INTERVAL_MS`, `MeshManager.kt:7950-7979`), and at stop (knit-next ADR 2026-10.k8ge).
    public var seenBankMilliseconds: Int64
    /// Whether a fetch queries the neighbours that answer one before it asks for a blob (`BuildConfig.BLOB_QUERY`,
    /// knit-next ADR 2026-10.6e5t): on in the app, in every build, and in the Linux peer. Off, the default tests start
    /// from, every neighbour gets the blind round. Answering a query is on whatever this says.
    public var queriesBlobHolders: Bool
    /// How long someone's typing cue shows after it lands, unless another pushes it out (`TYPING_TTL_MS`,
    /// `TypingTracker.kt:111`).
    public var typingLifetimeMilliseconds: Int64
    /// How long after one of our typing cues the next may go to the same thread (`TYPING_SEND_INTERVAL_MS`,
    /// `ChatViewModel.kt:2542`): the first keystroke after a quiet spell sends one at once, and the rest wait it out.
    public var typingIntervalMilliseconds: Int64
    /// The forward-secrecy ratchet's switch (ADR 2026-10.5sk9): on in the app, in every build, and in the Linux peer; off,
    /// the default tests start from, and through a debug build's `-ratchet off` or the peer's `--no-ratchet`. On, our signed
    /// profile carries our prekey and ``capabilities``' three ratchet bits, kept and rotated in the identity's store, and
    /// DMs and groups seal and open with the ratchet toward peers whose profiles claim it. Off, the profile is what it was
    /// before the ratchet but for ``Capabilities/linkProof``, ``Capabilities/blindAdvert`` and ``Capabilities/linkSeal``, and
    /// nothing seals with it. The HELLO and the advert carry ``Capabilities/local`` either way, since Android reads these
    /// bits from the pinned profile alone (`CryptoScheme.kt:11-13`). Taking peers' prekeys runs either way, since it sends
    /// nothing.
    public var ratchet: Bool
    /// Post-quantum's switch (the `pqxdh` contract, §2; ADR 2026-12.w2fp): on in the app, in every build, and in knit-peer
    /// since the paired change's interop run passed (revision 35); off, the default tests start from, as the ratchet's is,
    /// and through a debug build's `-pq off` or knit-peer's `--no-pq`. It needs ``ratchet`` on and ``postQuantumGate``
    /// open, so below iOS 26 the build stays classical with it on; and once this identity has published a `pqkeys` frame
    /// or pinned a peer's ML-DSA key, turning it off keeps post-quantum on (``PostQuantumMode``).
    public var postQuantum: Bool
    /// Whether this OS runs ML-KEM and ML-DSA: iOS 26 or macOS 26 and later, always on Linux, and shut by a test that plays
    /// an iPhone on iOS 18 to 25.
    public var postQuantumGate: PostQuantumGate
    /// Whether this build draws a link's preview card (ADR 2026-11.hcvg): on in the app's live mesh, in every build since
    /// link previews shipped (ADR 2026-11.j45a), and off in the sample chats, knit-peer and the tests. On, our signed
    /// profile carries ``Capabilities/linkPreview``, the promise Android reads from it alone before it attaches a card to a
    /// DM or a group toward us (`audienceCannotRenderCards`). The HELLO and the advert carry ``Capabilities/local`` either
    /// way, which never holds it: a mesh that draws no card must not claim it.
    public var linkPreviews: Bool
    /// Whether this phone mints, rotates and sends its own presence keys (`BuildConfig.PRESENCE_KEYS`; ADR 2026-11.prsp): on
    /// in the app, in every build, and in knit-peer unless `--no-presence-keys`; off, the default tests start from. Off,
    /// nothing is minted, rotated or sealed, and the leavers' stored keys still go. On with the ratchet's switch off, our
    /// keys are minted and rotated and never sent: a ctl 11 is sealed by the ratchet alone.
    public var sendsOwnPresenceKeys: Bool
    /// Whether the presence keys' per-decision trail is logged (`presenceDebugLog`, `MeshManager.kt:436-442` at knit-next
    /// `cad69c77b`): a new generation, a sweep, a send, each naming ids and generations, never a key or a tag. Dated, these
    /// say when the user blocked someone, so the app sets it in a debug build alone, and knit-peer, a test bench, always.
    public var logsPresenceKeyTrail: Bool
    /// What a quote rebuilt from its original says for a shared location in its words (`QuoteLabels.location`, ADR
    /// 2026-11.6rgb), in the reader's language. The app passes its composer's own; knit-peer and the tests keep Android's
    /// English one, ``GeoUri/label``, as Android's rigs do (`QuoteLabels.ENGLISH`).
    public var positionLabel: String
    /// The label a quote rebuilt from its original carries for what the original carried with no words: a GIF, a file or
    /// a voice note, in the reader's language (`QuoteLabels`, knit-next ADR 2026-10.gpa3). The app passes its composer's
    /// own; without one, as in knit-peer and the tests, such a quote carries no words, and a photo reads as one.
    public var quoteLabel: @Sendable (MessageAttachment) -> String?

    /// What our signed profile advertises while it carries our prekey: ``Capabilities/local`` (`0x1C015F`) with the switch
    /// on, and without ``Capabilities/ratchetSuite`` (`0x1C000F`) with it off. ``Capabilities/linkProof``,
    /// ``Capabilities/blindAdvert`` and ``Capabilities/linkSeal`` ride either way, and so do ``drawnCapabilities``'s bits:
    /// `0x1C055F` in the app.
    public var capabilities: Capabilities {
        (ratchet ? .local : Capabilities.local.subtracting(.ratchetSuite)).union(drawnCapabilities)
    }

    /// The bits our signed profile adds for what this build draws, prekey or none: ``Capabilities/linkPreview`` while
    /// ``linkPreviews`` is on.
    public var drawnCapabilities: Capabilities {
        linkPreviews ? .linkPreview : []
    }

    /// knit-next's cadences unless told otherwise: 60 s, 10 min, 15 min, 12 h and the bank's 60 s, and typing's 12 s and 8 s. The ratchet
    /// and post-quantum are off unless asked for, as the blob query is: the app and the peer ask, and a test starts from the
    /// build before them.
    @preconcurrency
    public init(
        router: Router.Configuration = Router.Configuration(),
        reofferMilliseconds: Int64 = 60_000,
        sweepMilliseconds: Int64 = 600_000,
        healMilliseconds: Int64 = 900_000,
        republishMilliseconds: Int64 = 43_200_000,
        seenBankMilliseconds: Int64 = 60_000,
        queriesBlobHolders: Bool = false,
        typingLifetimeMilliseconds: Int64 = 12_000,
        typingIntervalMilliseconds: Int64 = 8000,
        ratchet: Bool = false,
        postQuantum: Bool = false,
        postQuantumGate: PostQuantumGate = .system,
        linkPreviews: Bool = false,
        sendsOwnPresenceKeys: Bool = false,
        logsPresenceKeyTrail: Bool = false,
        positionLabel: String = GeoUri.label,
        quoteLabel: @escaping @Sendable (MessageAttachment) -> String? = { _ in nil }
    ) {
        self.router = router
        self.reofferMilliseconds = reofferMilliseconds
        self.sweepMilliseconds = sweepMilliseconds
        self.healMilliseconds = healMilliseconds
        self.republishMilliseconds = republishMilliseconds
        self.seenBankMilliseconds = seenBankMilliseconds
        self.queriesBlobHolders = queriesBlobHolders
        self.typingLifetimeMilliseconds = typingLifetimeMilliseconds
        self.typingIntervalMilliseconds = typingIntervalMilliseconds
        self.ratchet = ratchet
        self.postQuantum = postQuantum
        self.postQuantumGate = postQuantumGate
        self.linkPreviews = linkPreviews
        self.sendsOwnPresenceKeys = sendsOwnPresenceKeys
        self.logsPresenceKeyTrail = logsPresenceKeyTrail
        self.positionLabel = positionLabel
        self.quoteLabel = quoteLabel
    }
}
