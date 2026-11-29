import KnitCrypto
import KnitWire

/// Subscriptions, refusals, parks and stamps (`subscribe`, `handleScopeError`, `stampFor`, `demanded`,
/// `ScopeSync.kt:2955-2977`, `:3271-3316`; spec §8, C-9.1-5).
extension ScopeHeal {
    /// What a request for `scope` carries for proof of work.
    enum StampNeed: Sendable, Equatable {
        /// Nothing: the spool asked none.
        case unasked
        /// This stamp, mined before and still in its window.
        case stamp(PowStamp)
        /// One is being mined; the request waits for it.
        case waiting
    }

    /// Subscribes every table scope not subscribed on this connection, not parked and not waiting on a stamp, at most one
    /// pass per ``ScopeHeal/healFloorMilliseconds`` (so a spool that refuses `internal` costs a `sub` per interval, not
    /// per record), in `sub`s of at most ``ScopeHeal/subBatch`` scopes. Scopes that left the table are forgotten on the
    /// connection first.
    ///
    /// The pass holds itself to the spool's `maxScopes` (``SpoolSession/subscriptionRoom``) in the table's order, so a
    /// spool's cap drops the other retiring scopes and the least recent peers first. The two scopes our own pending reset
    /// rides (``SpoolScope/resetInit``) take the room as one: both or neither, and a pair that does not fit leaves the room
    /// to the next scope, so no cap keeps the new scope, which the peer cannot read yet, and drops the one it reads. A
    /// pair whose replaced scope is already subscribed needs room for the new one alone; on a connection already at its
    /// cap, it waits for the connection to end, as a new scope does in Kotlin.
    ///
    /// A scope waiting on a stamp holds its room while it waits, a pair's member included: a proof-of-work spool refuses
    /// the first `sub` of a scope it does not hold, and the new scope of a reset is always new, so a later scope must not
    /// take the room its search holds, nor a stamp that lapsed at the UTC day's end split the pair. A scope given no room
    /// asks no stamp.
    mutating func syncSubscriptions(_ session: inout SpoolSession, now: SpoolNow) {
        session.retainSubscriptions(Set(states.keys))
        guard session.isReady, subsWanted, now.monotonic >= nextSubAt else {
            return
        }
        var subs: [ScopeSub] = []
        var stamped: Set<SpoolID> = []
        var room = session.subscriptionRoom
        var granted: Set<SpoolID> = []
        for scope in table where wanted(scope, session: session, now: now) {
            if !granted.contains(scope.id) {
                // A pending pair's members this pass wants, a stamp's wait included, taken together; any other scope alone.
                let unit =
                    scope.resetInit == nil
                    ? [scope.id]
                    : table.filter { $0.resetInit != nil && $0.peer == scope.peer && wanted($0, session: session, now: now) }.map(\.id)
                guard unit.count <= room else {
                    continue
                }
                room -= unit.count
                granted.formUnion(unit)
            }
            switch stampNeed(scope.id, session: session, now: now) {
            case .unasked:
                subs.append(ScopeSub(scope: scope.id.bytes, bounds: ScopeFrames.bounds))
            case .stamp(let stamp):
                subs.append(ScopeSub(scope: scope.id.bytes, bounds: ScopeFrames.bounds, pow: stamp))
                stamped.insert(scope.id)
            case .waiting:
                demandStamp(scope.id, session: session, now: now)
            }
        }
        subsWanted = false
        guard !subs.isEmpty else {
            return
        }
        nextSubAt = SpoolSession.later(now.monotonic, by: Self.healFloorMilliseconds)
        let size = min(subBatch, subs.count)
        lastSubSize = size
        for start in stride(from: 0, to: subs.count, by: size) {
            let sent = session.subscribe(Array(subs[start..<min(start + size, subs.count)]), now: now.monotonic)
            guard !sent.isEmpty else {
                break
            }
            stampedSubs.formUnion(stamped.intersection(sent))
        }
    }

    /// Whether this pass takes room for `scope`: not subscribed here and not parked, whether or not it waits on a stamp.
    private func wanted(_ scope: SpoolScope, session: SpoolSession, now: SpoolNow) -> Bool {
        !session.isSubscribed(scope.id) && !isParked(scope.id, now: now.monotonic)
    }

    /// The spool refused a scope (a `sub`'s scoped `err`, or a batch's unscoped one), and the session forgot it
    /// (`handleScopeError`, `:2955-2977`). Only `quota` and `pow` park it, for the session's clamped
    /// ``SpoolRefusal/parkMilliseconds``, which is set for every code, so the gate is the code. A first `pow` for a `sub`
    /// that carried no stamp asks one mined and parks nothing. A `malformed` refusal is the batch's: the next pass sends
    /// `sub`s half the size, down to one scope each (P3a's review). Anything else is subscribed again on the next pass.
    ///
    /// Every `pow` keeps its park with the demand (``ScopeState/demandPark``): an answer that ends the demand with no stamp
    /// parks the scope for it (``endUnmetDemand(_:now:)``).
    mutating func scopeRefused(_ scope: SpoolID, _ refusal: SpoolRefusal, session: inout SpoolSession, now: SpoolNow) {
        guard states[scope] != nil else {
            return
        }
        let wasStamped = stampedSubs.remove(scope) != nil
        subsWanted = true
        if refusal.code.is(SpoolErrorCode.pow) {
            states[scope]?.demandPark = refusal.parkMilliseconds
            if !wasStamped, session.powBits > 0, states[scope]?.stampDemanded == false {
                demandStamp(scope, session: session, now: now)
            } else {
                states[scope]?.stamp = nil
                park(scope, for: refusal.parkMilliseconds, now: now)
            }
        } else if refusal.code.is(SpoolErrorCode.quota) {
            park(scope, for: refusal.parkMilliseconds, now: now)
        } else if refusal.code.is(SpoolErrorCode.malformed) {
            subBatch = min(subBatch, max(lastSubSize / Self.subBatchShrink, 1))
        }
    }

    /// Parks `scope` until `now + milliseconds`: neither subscribed nor healed until then (C-9.1-5).
    mutating func park(_ scope: SpoolID, for milliseconds: Int64, now: SpoolNow) {
        states[scope]?.parkedUntil = SpoolSession.later(now.monotonic, by: milliseconds)
        counts.parks += 1
    }

    /// What a request for `scope` carries (`stampFor`, `:3300-3316`): a stamp only after the spool asked for one (C-8-4),
    /// the one held while ``usableStamp(_:session:now:)`` takes it, or a new one asked of the caller.
    func stampNeed(_ scope: SpoolID, session: SpoolSession, now: SpoolNow) -> StampNeed {
        guard session.powBits > 0, let state = states[scope], state.stampDemanded else {
            return .unasked
        }
        if let stamp = usableStamp(scope, session: session, now: now) {
            return .stamp(stamp)
        }
        return .waiting
    }

    /// The stamp held for `scope` while it is still in its window and meets the session's `powBits` (P4b2, this port's
    /// own rule: Kotlin's stamp cache keys by scope alone). A stamp mined for a spool that asked fewer bits is not sent to one
    /// that asks more.
    func usableStamp(_ scope: SpoolID, session: SpoolSession, now: SpoolNow) -> PowStamp? {
        guard let state = states[scope], let stamp = state.stamp, state.stampBits >= session.powBits,
            SpoolPow.reusable(stampDay: stamp.day, nowMs: now.wall)
        else {
            return nil
        }
        return stamp
    }

    /// The spool asked a stamp of `scope`: one is mined for today at the session's bits, unless one is already, one held
    /// meets them, the day's allowance is spent, or the scope is retiring and its drain ends within the table's reconcile.
    /// Every caller passes a scope of the table.
    ///
    /// The day's allowance spent ends the demand (``endUnmetDemand(_:now:)``): the scope parks for the spool's hint and then
    /// sends a plain `sub`, which a spool that has since been given the scope takes. The retiring skip ends it too, with its
    /// own park, at most until the drain ends; the scope leaves the table within it. Neither parks until the day rolls (ADR
    /// 2026-11.adrq, amended after the 2026-11-28 trial). The early return (no bits, a search in flight, a usable stamp)
    /// keeps the demand: a search answers it, and a stamp goes in the next request.
    mutating func demandStamp(_ scope: SpoolID, session: SpoolSession, now: SpoolNow) {
        states[scope]?.stampDemanded = true
        guard session.powBits > 0, mining[scope] == nil, usableStamp(scope, session: session, now: now) == nil else {
            return
        }
        // A retiring scope about to leave the table is not worth a search: it parks until it leaves (P4b2). Both times are
        // this phone's own wall clock; a wrapped difference is far off and parks nothing.
        if let until = scopesById[scope]?.retiringUntil, until &- now.wall < SpoolPlane.reconcileMilliseconds {
            counts.stampsRetiring += 1
            endDemand(scope)
            park(scope, for: max(until &- now.wall, SpoolSession.minParkMilliseconds), now: now)
            return
        }
        let day = SpoolPow.utcDay(nowMs: now.wall)
        if states[scope]?.minedDay != day {
            states[scope]?.minedDay = day
            states[scope]?.minedToday = 0
        }
        if let state = states[scope], state.minedToday >= Self.maxStampsPerDay {
            counts.stampsCapped += 1
            endUnmetDemand(scope, now: now)
            return
        }
        let request = SpoolMiningRequest(serial: nextSerial, relay: relay, scope: scope, day: day, bits: session.powBits)
        nextSerial += 1
        mining[scope] = request
        outbox.append(.mine(request))
    }

    /// A demand met with no stamp ends (ADR 2026-11.adrq, amended after the 2026-11-28 trial; this port's own mechanism):
    /// the scope parks for the spool's hint, the clamped park of the `pow` refusal that started or last met the demand
    /// (``ScopeState/demandPark``, Kotlin's `refusedUntil`, `ScopeSync.kt:3312-3334` at knit-next `989abec66`), or the
    /// shortest park when none was kept. The next pass then sends a plain `sub` and a subscribed scope's next push goes
    /// stampless, as Kotlin's `SUB` does when `stampFor` finds none (`:1995-2005`, `:3707-3723`): a spool a peer has since
    /// given the scope takes it (spec S-6.4-2, C-8-4), and one that refuses it again starts a new demand, which the miner
    /// answers from its cache or its budget with no search. So a spool that keeps refusing costs a `sub` and an `err` per
    /// park, and the scope is dark at most a park, never the miner's own wait of up to a day (the lab iPhone's trial).
    ///
    /// Kotlin keeps the demand until a `digest` and mines again on every `SUB`, which its park bounds; the wire is the same.
    mutating func endUnmetDemand(_ scope: SpoolID, now: SpoolNow) {
        let milliseconds = states[scope]?.demandPark ?? SpoolSession.minParkMilliseconds
        endDemand(scope)
        park(scope, for: milliseconds, now: now)
    }

    /// Forgets `scope`'s demand and the park kept with it: the spool holds the scope (a `digest`), or the demand was met
    /// with no stamp.
    mutating func endDemand(_ scope: SpoolID) {
        states[scope]?.stampDemanded = false
        states[scope]?.demandPark = nil
    }

    /// The miner's answer to `request` (P4b2). Found: the stamp is kept with the bits it actually meets and counts toward
    /// ``maxStampsPerDay`` whether a search or the engine's cache produced it, and the scope is subscribed and pushed again
    /// at once. Exhausted (no stamp exists below ``SpoolPow/maxTries`` for that (scope, day, bits)) and over budget end the
    /// demand (``endUnmetDemand(_:now:)``): the scope parks for the spool's hint, never for the answer's own wait, which
    /// binds the miner alone. A later ask for the value is answered from the miner's cache or budget with no search.
    ///
    /// The answer reaches the heal whether or not a session is open (P4b1): `mining` is cleared, the stamp kept and counted
    /// and the scope marked wanted, and only the `sub` waits for a session. So a search outlives the connection that asked
    /// for it, and the next connection's `sub` carries the stamp with no second search.
    /// Answers whether the heal took the answer: one whose serial the heal no longer waits on changes nothing.
    @discardableResult
    mutating func stampMined(
        _ request: SpoolMiningRequest, _ answer: SpoolStampAnswer, session: inout SpoolSession?, now: SpoolNow
    ) -> Bool {
        guard mining[request.scope] == request else {
            return false
        }
        // `adopt` cancels the mining of a scope that leaves the table, so a request still in `mining` is a table scope's.
        mining[request.scope] = nil
        switch answer {
        case .found(let counter, let bits):
            // `demandStamp` set the request's day as `minedDay` when it asked, and asks nothing more while it is mined.
            states[request.scope]?.minedToday += 1
            states[request.scope]?.stamp = PowStamp(counter: counter, day: request.day)
            states[request.scope]?.stampBits = bits
            dirty.insert(request.scope)
            subsWanted = true
            nextSubAt = .min
            if var open = session {
                syncSubscriptions(&open, now: now)
                session = open
            }
        case .exhausted, .overBudget:
            endUnmetDemand(request.scope, now: now)
        }
        return true
    }
}
