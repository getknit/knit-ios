/// Bounded runs (ADR 2026-11.adrq, G3a): a drain, which keeps the open sessions running after the app leaves the front until
/// the plane is quiet or its end, then pauses; and a window, which runs a paused plane under a background refresh with one dial
/// per relay, until quiet or its end, then pauses. Neither mines: the miner stays paused through both (adrq: no hashing while
/// paused), so a stamp demand waits for the front. A resume during either upgrades it to a full run.
///
/// **The end decides at every entry.** A tick, a socket's open, a dial's answer, an inbound record, a send's end, a search's
/// result and ``Mesh/settle()`` each pause the plane first once the end has passed: iOS can suspend Knit mid-drain, and the
/// next wake must send no `sub`, LIST or push before its timer fires (P6: a Bluetooth wake opens no relay connection).
///
/// **Held dials never spin the timer.** A drain holds every relay's dial and a window every relay it already dialled; a held
/// relay keeps the redial a failure or a session's end set in ``SpoolLink/nextDialAt``, and ``nextDeadline`` leaves it out and
/// reports the run's end instead.
extension SpoolPlane {
    /// A drain or a window, and when it ends on the monotonic clock.
    struct BoundedRun: Sendable, Equatable {
        enum Kind: Sendable, Equatable {
            /// Open sessions run on, and nothing new is dialled.
            case drain
            /// A paused plane runs, each relay dialled once.
            case window
        }

        var kind: Kind
        var until: Int64
    }

    /// How a run ended.
    enum RunEnd: Sendable, Equatable {
        /// Every relay was quiet.
        case quiet
        /// The end came first.
        case timedOut
        /// A resume made it a full run.
        case upgraded
        /// A pause, or the mesh's stop, came first.
        case cut
    }

    /// What the runs did, engine-wide, for `status` and the log: no relay, host or scope.
    struct RunCounts: Sendable, Equatable {
        var drains = 0
        var drainsQuiet = 0
        var drainsTimedOut = 0
        var windows = 0
        var windowsQuiet = 0
        var windowsTimedOut = 0
        var runsUpgraded = 0
        var runsCut = 0
    }

    /// Whether `relay`'s dial waits for the run to end: every relay's in a drain, and in a window a relay it already dialled
    /// or whose floor lies past its end.
    func dialHeld(_ relay: SpoolRelayHandle) -> Bool {
        switch bounded?.kind {
        case .drain:
            true
        case .window:
            windowDone.contains(relay)
        case nil:
            false
        }
    }

    // MARK: Arming

    /// Keeps the open sessions running until the plane is quiet or `milliseconds` pass, then pauses: no dial starts meanwhile,
    /// though one in flight may open, and the miner pauses at once. A paused plane stays as it is. A drain during a run keeps
    /// the earlier end; a window it cuts holds its dials from now on.
    mutating func drain(within milliseconds: Int64, engine: MeshEngine) {
        guard !paused else {
            return
        }
        let until = SpoolSession.later(engine.clock.monotonicMilliseconds(), by: max(milliseconds, 0))
        if let current = bounded {
            bounded = BoundedRun(kind: .drain, until: min(current.until, until))
            if current.kind == .window {
                runCounts.drains += 1
            }
        } else {
            bounded = BoundedRun(kind: .drain, until: until)
            runCounts.drains += 1
            miner.pause()
        }
        windowDone.removeAll()
    }

    /// Runs a paused plane until it is quiet or `milliseconds` pass, then pauses, as ``resume(engine:)`` would except that the
    /// miner stays paused and each relay gets one dial, no sooner than its floors (``dialFloor(_:_:)``): every relay due now is
    /// dialled in this turn, and one whose floor lies past the end is done. A dial that fails, or a session that ends, is not
    /// tried again inside the window. The miner's load is tried, so a stamp its cache holds still answers.
    ///
    /// A window during a drain makes it a window that ends at the later of the two: each relay with a session or a dial is
    /// done, and each idle one gets its one dial no sooner than its backoff. A window during a window ends at the later end. A
    /// plane that runs in full stays as it is.
    mutating func openWindow(for milliseconds: Int64, engine: MeshEngine) {
        let now = engine.clock.monotonicMilliseconds()
        let until = SpoolSession.later(now, by: max(milliseconds, 0))
        pruneAskedFloors(now: now)
        if paused {
            paused = false
            bounded = BoundedRun(kind: .window, until: until)
            runCounts.windows += 1
            windowDone.removeAll()
            for relay in relays.keys {
                relays[relay]?.link.failures = 0
                planWindowDial(relay, from: now, until: until)
            }
            dialDue(engine: engine)
            loadMiner(engine: engine, now: SpoolNow(monotonic: now, wall: engine.clock.wallMilliseconds()))
            return
        }
        guard let current = bounded else {
            return
        }
        let end = max(current.until, until)
        bounded = BoundedRun(kind: .window, until: end)
        guard current.kind == .drain else {
            return
        }
        runCounts.windows += 1
        windowDone.removeAll()
        for (relay, state) in relays {
            if state.link.phase == .idle {
                var from = now
                if let backoff = state.link.nextDialAt {
                    from = max(from, backoff)
                }
                planWindowDial(relay, from: from, until: end)
            } else {
                windowDone.insert(relay)
            }
        }
        dialDue(engine: engine)
    }

    /// Sets `relay`'s one window dial no sooner than `at` and its floors, or marks it done when that lies past `until`.
    private mutating func planWindowDial(_ relay: SpoolRelayHandle, from at: Int64, until: Int64) {
        let due = dialFloor(relay, at)
        relays[relay]?.link.nextDialAt = due
        if due >= until {
            windowDone.insert(relay)
        }
    }

    /// A resume during a drain or window: the run and its end go, and the plane runs in full. An open session is kept and
    /// never redialled. An idle relay with no redial, or one the window spent its dial on (the window resumed a paused plane,
    /// so its own failure is no backoff the front inherits), is due now, no sooner than its floors; one whose backoff the
    /// front left running keeps its redial and its count (P6: a second resume never zeroes a backoff). Then the dials due, the
    /// miner's load, and the miner runs again in this turn.
    mutating func upgrade(engine: MeshEngine) {
        let window = bounded?.kind == .window
        let spent = windowDone
        closeRun(.upgraded)
        let now = engine.clock.monotonicMilliseconds()
        pruneAskedFloors(now: now)
        for (relay, state) in relays where state.link.phase == .idle {
            if state.link.nextDialAt == nil || (window && spent.contains(relay)) {
                let due = dialFloor(relay, now)
                relays[relay]?.link.nextDialAt = due
            }
        }
        dialDue(engine: engine)
        let at = SpoolNow(monotonic: now, wall: engine.clock.wallMilliseconds())
        loadMiner(engine: engine, now: at)
        deliver(miner.resume(now: at), engine: engine)
    }

    // MARK: Ending

    /// Pauses the plane when a run's end has passed, counted as timed out. Answers whether it did.
    @discardableResult
    mutating func endRunIfDue(engine: MeshEngine) -> Bool {
        guard let current = bounded, engine.clock.monotonicMilliseconds() >= current.until else {
            return false
        }
        closeRun(.timedOut)
        pause(engine: engine)
        return true
    }

    /// What ``Mesh/settle()`` asks after every input, once the custody mark, the table and the plane's sends have gone out: a
    /// run whose end passed pauses as timed out, and one whose every relay is quiet pauses as quiet. Answers whether it paused.
    mutating func settleRun(engine: MeshEngine) -> Bool {
        if endRunIfDue(engine: engine) {
            return true
        }
        guard bounded != nil, isQuiet(now: engine.clock.monotonicMilliseconds()) else {
            return false
        }
        closeRun(.quiet)
        pause(engine: engine)
        return true
    }

    /// Counts how the run ended and forgets it.
    mutating func closeRun(_ end: RunEnd) {
        let drain = bounded?.kind == .drain
        switch end {
        case .quiet:
            if drain {
                runCounts.drainsQuiet += 1
            } else {
                runCounts.windowsQuiet += 1
            }
        case .timedOut:
            if drain {
                runCounts.drainsTimedOut += 1
            } else {
                runCounts.windowsTimedOut += 1
            }
        case .upgraded:
            runCounts.runsUpgraded += 1
        case .cut:
            runCounts.runsCut += 1
        }
        bounded = nil
        windowDone.removeAll()
    }

    // MARK: Quiet

    /// Whether every relay is quiet at `now`: nothing owed on any connection, and no dial to wait for.
    func isQuiet(now: Int64) -> Bool {
        relays.allSatisfy { relayQuiet($0.key, $0.value, now: now) }
    }

    /// One relay's quiet. With no session: no dial in flight, and in a window no dial due before its end. With one: nothing
    /// queued or in flight to send, no reader waiting for the inbound budget, and its heal owes nothing on the connection
    /// (``ScopeHeal/isQuiet(session:now:)``).
    private func relayQuiet(_ handle: SpoolRelayHandle, _ relay: Relay, now: Int64) -> Bool {
        switch relay.link.phase {
        case .dialing:
            return false
        case .idle:
            guard let run = bounded, run.kind == .window, !windowDone.contains(handle), let due = relay.link.nextDialAt else {
                return true
            }
            return due >= run.until
        case .open:
            return relay.outgoing.isEmpty && relay.link.sending == nil && !relay.link.readerParked
                && relay.session.map { relay.heal.isQuiet(session: $0, now: now) } == true
        }
    }

    /// The runs' counts by name, for `status` and the log.
    var runCountWords: [String: Int] {
        [
            "drains": runCounts.drains, "drainsQuiet": runCounts.drainsQuiet, "drainsTimedOut": runCounts.drainsTimedOut,
            "windows": runCounts.windows, "windowsQuiet": runCounts.windowsQuiet, "windowsTimedOut": runCounts.windowsTimedOut,
            "runsUpgraded": runCounts.runsUpgraded, "runsCut": runCounts.runsCut,
        ]
    }
}

extension ScopeHeal {
    /// Whether this heal owes nothing more on `session` at `now` (G3a's quiet): the session ready, no `sub` and no request in
    /// flight, no round or step running, and no scope owed a look. A scope parked or waiting on a stamp owes nothing here: the
    /// miner stays paused through a drain or window, and a park outlasts it.
    ///
    /// It reads the marks, never the cached fold: ``ScopeState/localFold`` is the last round's and still matches the anchor
    /// after a custody change until the next round runs. A scope owes a look while it is dirty, owes a listing it can send
    /// (subscribed here), or is owed a `sub` pass that would name it (not subscribed, room left). A steady state that never
    /// converges on this connection (an invalid id the spool still holds, a listing refused whole, a push deferred by the
    /// budget or refused) leaves no mark, so it reads quiet: the frame stays in custody for the next connection.
    func isQuiet(session: SpoolSession, now: Int64) -> Bool {
        guard session.isReady, session.subsInFlight.isEmpty, session.pending.isEmpty, round == nil, step == nil else {
            return false
        }
        let owes = { (scope: SpoolID) in !isParked(scope, now: now) && !waitsOnStamp(scope) }
        let subOwed = subsWanted && session.subscriptionRoom > 0 && table.contains { !session.isSubscribed($0.id) && owes($0.id) }
        let listOwed = states.contains { $0.value.listOwed && session.isSubscribed($0.key) && owes($0.key) }
        return !subOwed && !listOwed && !dirty.contains(where: owes)
    }

    /// Whether `scope` waits on a stamp: demanded by the spool, or being mined.
    func waitsOnStamp(_ scope: SpoolID) -> Bool {
        states[scope]?.stampDemanded == true || mining[scope] != nil
    }
}
