public import KnitWire
public import Observation

/// What the composer holds while a location is staged (`ChatViewModel.StagedLocation`): the best reading so far, `nil` while
/// the first is sought, the tile's state, and whether the grant is approximate, so the tile can say a wide radius is by
/// design rather than bad luck.
public struct StagedLocation: Sendable, Equatable {
    /// The tile's state.
    public enum Status: Sendable, Equatable {
        /// Listening, nothing yet: the one state with a spinner, and the window bounds it.
        case acquiring
        /// Listening, with a reading the tile shows and keeps tightening.
        case refining
        /// The window closed, or the reading was good enough: nothing listens, and what is shown is what goes.
        case ready
        /// The window closed with no reading at all, and the tile offers Try Again.
        case failed
        /// Location Services are off for the whole phone: nothing can answer until they are on.
        case servicesOff
    }

    /// The best reading so far, or `nil`.
    public var fix: LocationFix?
    /// The tile's state.
    public var status: Status
    /// What the grant allows, or `nil` while Location Services are off and it cannot be read.
    public var precision: LocationPrecision?

    /// The position a send carries, or `nil` while there is none.
    public var point: GeoPoint? { fix?.point }
}

/// The composer's location (`ChatViewModel.kt:2467-2625`, ADR 2026-11.6rgb, P3): the one-time disclosure, the grant, and a
/// position staged until Send. It listens from Send Your Location for at most ``LocationFixPolicy/refineWindow``, or until
/// a reading is good enough, and freezes. **This is the only place in Knit that iterates ``LocationSource/readings()``**:
/// Knit reads the position only when asked to, and a second listener anywhere is a bug.
///
/// One composer belongs to one thread's ``ChatModel``, so a staged location never follows the user into another chat: a
/// position meant for a sealed DM never posts in Nearby. Leaving the thread or Knit freezes it, and coming back opens a
/// fresh window, since the phone may well have moved. It also comes back after Settings turned Location Services on, which
/// Android misses.
@preconcurrency
@MainActor
@Observable
public final class LocationComposer {
    /// The staged location, or `nil`.
    public private(set) var staged: StagedLocation?
    /// Whether the one-time disclosure is up (`showLocationConsent`).
    public var asksConsent = false
    /// Whether the grant was refused, which the screen says with the way to Settings until it is dismissed.
    public var refused = false
    /// Whether the last Send waited for a first reading (`chat_location_not_ready`), which the screen says until it is
    /// dismissed. The draft and the tile stay.
    public var notReady = false

    @ObservationIgnored private let sharing: LocationSharing
    @ObservationIgnored private let consented: () -> Bool
    @ObservationIgnored private let consent: () -> Void
    @ObservationIgnored private var made: (any LocationSource)?
    /// The window under way, if any.
    @ObservationIgnored private var window: Task<Void, Never>?
    /// Counts starts, so a window cancelled by a later start leaves the later one's tile alone.
    @ObservationIgnored private var generation = 0
    /// Whether leaving cut a window short, so coming back opens a fresh one.
    @ObservationIgnored private var paused = false

    /// A composer reading from what `sharing` makes, which asks `consented` whether the disclosure was read on this install
    /// and records it with `consent`.
    public init(sharing: LocationSharing, consented: @escaping () -> Bool, consent: @escaping () -> Void) {
        self.sharing = sharing
        self.consented = consented
        self.consent = consent
    }

    private var source: any LocationSource {
        if let made {
            return made
        }
        let fresh = sharing.source()
        made = fresh
        return fresh
    }

    /// Send Your Location (`attachLocation`): the first use on this install reads the disclosure, and after that the grant
    /// is asked for if it must be, and the window opens.
    public func attach() async {
        guard consented() else {
            asksConsent = true
            return
        }
        await start()
    }

    /// The disclosure's Continue (`acceptLocationConsent`): it is recorded and lowered, and Knit goes on to the grant.
    /// Nothing leaves the phone until the Send that follows.
    public func acceptConsent() async {
        consent()
        asksConsent = false
        await start()
    }

    /// The disclosure's Not Now: it lowers, and nothing is recorded, so the next tap asks again.
    public func declineConsent() {
        asksConsent = false
    }

    /// Opens a window (`startLocation`): Location Services first, since with them off iOS reads Knit's grant as refused;
    /// then the grant, asked for once; then the cached reading if it is fresh, and the readings until one is good enough
    /// or the window closes. It returns once the window is open, not once it closes.
    public func start() async {
        stopListening()
        paused = false
        generation += 1
        let started = generation
        let reader = source
        guard await reader.servicesEnabled() else {
            guard started == generation else {
                return
            }
            staged = StagedLocation(fix: nil, status: .servicesOff, precision: nil)
            note("services off")
            return
        }
        var access = reader.access
        if access == .notDetermined {
            access = await reader.requestAccess()
        }
        guard started == generation else {
            return
        }
        guard case .allowed(let precision) = access else {
            staged = nil
            refused = true
            note("refused")
            return
        }
        staged = StagedLocation(fix: nil, status: .acquiring, precision: precision)
        note("acquiring")
        if let seed = LocationFixPolicy.usableLastKnown(reader.lastKnown(), now: sharing.now()) {
            staged = StagedLocation(fix: seed, status: .refining, precision: precision)
        }
        let listener = Task {
            await self.listen(to: reader, precision: precision, generation: started)
        }
        // The window's end stops the listener; the listener ending first, good enough or with nothing to give, stops it.
        let timer = Task { [sleep = sharing.sleep] in
            try? await sleep(LocationFixPolicy.refineWindow)
            listener.cancel()
        }
        window = Task {
            await withTaskCancellationHandler {
                await listener.value
            } onCancel: {
                listener.cancel()
            }
            timer.cancel()
            if started == self.generation {
                self.freeze()
            }
        }
    }

    /// The window under way, for a test to wait on.
    var listening: Task<Void, Never>? { window }

    /// The tile's Try Again after a failure, its Refresh once a frozen reading has aged, and its Open Settings' return.
    public func refresh() async {
        if staged != nil {
            await start()
        }
    }

    /// The tile's cross, and a send that carried the location (`clearLocation`): it goes, and nothing listens.
    public func clear() {
        stopListening()
        generation += 1
        paused = false
        staged = nil
    }

    /// The thread or Knit left the screen (`pauseLocation`): a window under way freezes, so nothing listens behind it.
    public func pause() {
        guard window != nil else {
            return
        }
        stopListening()
        generation += 1
        paused = true
        freeze()
    }

    /// Back on screen (`resumeLocation`): a tile the pause froze opens a fresh window, and so does one that waited for
    /// Location Services, which Settings may have turned on meanwhile.
    public func resume() async {
        guard let staged, paused || staged.status == .servicesOff else {
            return
        }
        await start()
    }

    /// Listens until a reading is good enough or the stream ends, keeping the better reading each time.
    private func listen(to source: any LocationSource, precision: LocationPrecision, generation started: Int) async {
        for await fix in source.readings() {
            guard started == generation, let current = staged else {
                return
            }
            let best = LocationFixPolicy.better(current.fix, fix)
            staged = StagedLocation(fix: best, status: .refining, precision: precision)
            if LocationFixPolicy.isGoodEnough(best) {
                return
            }
        }
    }

    private func stopListening() {
        window?.cancel()
        window = nil
    }

    /// The window closed: what the tile holds is what goes, or there was nothing.
    private func freeze() {
        window = nil
        guard var frozen = staged, frozen.status == .acquiring || frozen.status == .refining else {
            return
        }
        frozen.status = frozen.fix == nil ? .failed : .ready
        staged = frozen
        note(frozen.fix == nil ? "failed" : "ready")
    }

    /// Notes a state change: its name alone, never a position.
    private func note(_ state: StaticString) {
        sharing.log?("location: \(state)")
    }
}
