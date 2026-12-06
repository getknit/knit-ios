import KnitStore
import KnitWire

/// The engine's periodic passes, which ``MeshEngine/advance()`` fires when each falls due (ADR 2026-09.gq84): the
/// 60-second re-offer, the sweep and the 15-minute heal (`MeshManager`'s `reofferToNeighborsPeriodically`,
/// `sweepExpired` and `heal` in knit-next), the blob re-arm the re-offer, a start and a link-up run, and the blob
/// collection a start and the sweep run (`BlobRepository.deleteOrphans`), with the reads it shares with a photo's replacement.
extension MeshEngine {
    /// The 60-second re-offer to every linked neighbour (`MeshManager.reofferToNeighborsPeriodically`): the blobs, keys
    /// and `pqkeys` frames we still lack, our digest, any ticks owed, and with the ratchet's switch on the group seeds it
    /// never acknowledged and the resets our floor refused whose floor has ended.
    /// A Bluetooth link stays up, so this is what reconciles custody that drifts after link-up, and what opens a blob's next
    /// cycle, which moves it one hop nearer.
    ///
    /// Only the digest backs off (the `custody-carry-policy` contract, §7, ``ReofferBackoff``): a neighbour whose last offers
    /// drew nothing is offered at gaps of 60, 120, 240, 480, then 600 s, judged on this tick's `now`, and each tick that holds
    /// one back is counted. Its ticks, seeds and key asks still go on every tick.
    func reoffer(now: Int64) {
        // First, and whoever is linked: a reset's second re-seal is due by the clock, not by a link (knit-next
        // `MeshManager.kt:2815-2818` at `4f3cd995`, ADR 2026-10.dmgw).
        resealSecondPass()
        // Clock-driven too, and outside the link-set guards: a reset our floor refused opens again from its own bytes once
        // the floor ends (knit-next `MeshManager.kt:4206-4207` at `f018bc8ce`, its ADR 2026-11.sfms).
        reopenFlooredResets()
        let neighbors = neighborIds
        rewantMissingBlobs(sparing: [])
        stepBlobs()
        askForMissingKeys(to: neighbors)
        // The `pqkeys` asks due, each want at most once a cooldown (the `pqxdh` contract, §5).
        askDuePqKeys()
        let ids = stores.custody.liveIds(now: clock.wallMilliseconds())
        for peer in neighbors {
            if reoffers.isDue(peer, now: now) {
                transport.sendDigest(ids, to: peer)
                reoffers.offered(peer, now: now)
            } else {
                custodyRounds.custodyReoffersHeld += 1
            }
            sendOwedTicks(to: peer)
            // The group seeds it never acknowledged, floored, with the switch on (`MeshManager.kt:2467`, phase P6b).
            flushPendingGroupKeys(for: peer, force: false)
        }
    }

    /// Expired and oversize custody (knit-next #227), custodied profiles and kept proofs of key over the profile cap (ADR
    /// 2026-10.r88m), the room's and the message requests' retention (`sweepLocalStorage`), parked frames, stale key wants,
    /// aged-out ticks, reactions left with no message and stale kept prefixes (`MeshManager.sweepExpired`), then the
    /// ratchet frames whose unit failed, opened again from the copies kept, and last the blobs nothing names that are older
    /// than an echo's life (knit-ios #20), which weighs the echo budget anew.
    func sweep() {
        let now = clock.monotonicMilliseconds()
        if stores.custody.sweepExpired(now: clock.wallMilliseconds()) > 0 {
            noteCustodyChanged()
            // The swept rows' ledger entries die with them.
            pruneCarryLedger()
        }
        // A proof of key a build without the profile cap kept; the pin stays (ADR 2026-10.r88m).
        stores.peers.deleteProfileFrames(longerThan: stores.custody.limits.maxProfileSignedBytes)
        // Before the orphan reactions, which then take a trimmed message's, and before the blobs, which then take its photo
        // once nothing names it (knit-ios #21).
        sweepRetention()
        pruneOrphanReactions()
        pendingInbound.sweep(now: now)
        // Beside the key-wait park, as Android sweeps both (`sweepExpired`, `MeshManager.kt:2333-2334`).
        pendingGroupKeys.sweep(now: now)
        keyExchange.sweep(now: now, owed: postQuantumState.remnantResets.livePeers(now: now))
        ackSync.sweep(now: now)
        if blobExchange.sweep(now: now) > 0 {
            syncAcceptedFiles()
        }
        // The kept prefixes past their hour, and those whose blob came some other way (`MeshManager.kt:2777`). A store
        // error reads as not held, which keeps the prefix to its hour.
        partials.sweep(now: now) { stores.blobs.contains($0) }
        // A face adopted before the photo's ceiling, over it, is cleared and let go (ADR 2026-10.r88m). A blocked person's
        // face is cleared too, however the block was written, so its bytes go below once past the cutoff (knit-ios #37).
        clearOversizePhotos()
        hideBlockedPhotos(of: stores.blocks.blockedNodeIds())
        replayFailedRatchetOpens()
        sweepUnnamedBlobs(storedBefore: clock.wallMilliseconds() - BlobExchange.wantMilliseconds)
    }

    /// The 15-minute heal pass (`MeshManager.heal`): re-ask for missing keys, seal the ✓✓ held for a session's answer, go
    /// over the ticks we owe, rotate our prekey when due, republish a stale profile, and, with the ratchet's switch on, fan
    /// our sealed profile to the sessions that confirmed since it last went (`broadcastSealedProfile`, `MeshManager.kt:974`,
    /// in Kotlin's order after the republish) and seal again the DMs and group messages a store failure left waiting (phases
    /// P5b and P6b).
    func heal() {
        askForMissingKeys(to: neighborIds)
        // The ✓✓ an answer's seal declined, sealed under any session answered since (`MeshManager.kt:2322` at knit-next
        // `989abec66`), before the ledger's owed ticks as Kotlin's heal orders them.
        flushAllHeldTicks()
        // The ✓✓ of an abandoned init held apart while we were quiet, released once we no longer are (the `pqxdh` contract,
        // §9, F2), after the flush, which their release runs itself.
        releaseAllQuietReAcks()
        // The v4 resets classical remnants made owed and that did not go (the `pqxdh` contract, §8, revision 28).
        retryOwedRemnantResets()
        // Then the held restore resets a decline that will clear kept, past their back-off (revision 38): never a fresh one.
        retryHeldResets()
        retryOwedTicks()
        syncPrekey(atStart: false)
        // The `pqkeys` frames our peers' profiles say we lack (the `pqxdh` contract, §5), and the asks then due.
        wantPqKeysAtHeal()
        askDuePqKeys()
        republishIfStale()
        broadcastSealedProfile()
        // Our intros: settled, withdrawn, or sent again past their 20 h floor (`retry`, `IntroSync.kt:246-265`; ADR
        // 2026-11.a25p).
        retryIntros()
        retryWaitingDirectMessages()
        retryWaitingGroupMessages()
        // Our at-once post-quantum re-roots, paced (the `pqxdh` contract, §9).
        reRootAtOnceSweep()
        // Our presence keys' pass whatever the revision says: the weekly, clock and mark advances, and the resend under a
        // root the peer's reset moved, which no hook here announces (ADR 2026-11.prsp).
        noteOwnPresenceKeyPassOwed()
    }

    /// Wants every blob the stores name and the blob store lacks (`rewantMissingBlobs`, knit-next ADR 2026-09.ptv8): the
    /// photos peers' profiles advertise, each with its owner as the author, and the photos messages carry, each with the
    /// sender of the earliest message naming it. The wants are a memo of the stores and never their source, so this runs
    /// at start, at link-up, at each 60 s re-offer, and when a thread is accepted. Then each accepted group's decided photo
    /// (``rearmGroupPhotos(besides:)``, ADR 2026-11.ra3t): shown when held, wanted as a photo when not. At link-up a linked
    /// peer's own photo is left to its push (`sparing`), and wanted at the next re-offer if it never came; Android leaves a
    /// lost push lost.
    ///
    /// A message's photo is wanted only for a row in a thread we fetch for, and a stranger's room photo only inside the
    /// room's bound (``rowsTaken(_:fetching:)``, knit-ios #21), read once for the pass. The rows are filtered before the
    /// author and the deadline are chosen, so a message request naming a contact's photo with an earlier `sentAt` never
    /// becomes its author, and a want of ours for a room photo the bound now leaves out is withdrawn. Android wants every
    /// row's (`MeshManager.kt` `rewantMissingBlobs`).
    ///
    /// A blocked person's photo is never wanted for their row (knit-ios #37), and a want of ours an older pass made for it
    /// is withdrawn first (``withdrawBlockedPhotos()``). Nor does this pass name a blocked sender as the author of a
    /// message's photo: the author is the sender of the earliest row nobody blocked sent, or nobody, and the photo is still
    /// wanted for a blocked sender's row (knit-next `9f11ce754`). A want an earlier pass armed keeps its author until it
    /// is armed afresh (`recordWant`), as in Kotlin.
    /// The block list is read once, outside a store unit: a failed read blocks nobody, which wants their photo and names
    /// them as before the block, until the next pass.
    ///
    /// Each is a want of our own, and its deadline is re-derived from the rows that name it (`wantAll`'s `until`,
    /// `PullThroughGate`, knit-next ADR 2026-10.2drc): a DM's custody window from its latest row, none for a group's or a
    /// room's, and none for a photo. A read of the rows that fails answers none, so nothing is wanted from them until the
    /// next pass, and a photo a message also names keeps the deadline it had, so a failed read never lifts a DM's.
    func rewantMissingBlobs(sparing: Set<NodeId>) {
        withdrawLeftOutRoomPhotos()
        withdrawBlockedPhotos()
        let blocked = stores.blocks.blockedNodeIds()
        let rows = rowsTaken(stores.messages.allAttachmentRows(), fetching: true)
        let missing = Set(rows.keys).subtracting(stores.blobs.held(among: Set(rows.keys)))
        let carried = stores.messages.attachmentHashes()
        var wanted: [BlobExchange.OwnWant] = []
        for peer in stores.peers.allPeers() where !sparing.contains(peer.nodeId) && !blocked.contains(peer.nodeId) {
            if let advertised = peer.advertisedAvatarHash, !stores.blobs.contains(advertised) {
                // A photo has no deadline, unless a message's row names the same blob. A message request's row is no
                // reason to lift or set one: its rows fold to none taken, which keeps the deadline the want had.
                let reach = carried.contains(advertised) ? PullThroughGate.reach(rows[advertised] ?? []) : .own(until: nil, rederived: true)
                // A photo alone keeps the photo's ceiling; one a row this pass takes also names keeps the attachment's
                // (ADR 2026-10.r88m). Only the rows taken: a message request's, or a room post outside the bound, is no
                // row the collector names, so it would fetch an over-ceiling photo at 8 MiB only to let it go again.
                let kind: BlobExchange.WantKind = rows[advertised] != nil ? .attachment : .photo
                wanted.append(BlobExchange.OwnWant(hash: advertised, author: peer.nodeId, reach: reach, kind: kind))
            }
        }
        for (hash, named) in rows.sorted(by: { $0.key < $1.key }) where missing.contains(hash) {
            // Never a blocked sender as the holder asked first (`RequestHold.askedFirst`, `RequestHold.kt:59-63` at knit-next
            // `main`, its ADR 2026-11.qu98's 2026-11-14 amendment): a DM thread accepted before the block stays accepted, so
            // their row still fetches the photo, with no holder named when it is the only one. The deadline folds every row.
            let author = named.first { !blocked.contains($0.senderId) }?.senderId
            wanted.append(BlobExchange.OwnWant(hash: hash, author: author, reach: PullThroughGate.reach(named)))
        }
        // The groups' photos after the rows' (ADR 2026-11.ra3t), in the same step so their queries share one frame.
        wanted += rearmGroupPhotos(besides: Set(wanted.map(\.hash)))
        wantBlobs(wanted)
    }

    /// Wants the photos of a thread the user just accepted, by accepting it, verifying its peer or scanning their code
    /// (knit-ios #21): the re-arm, then every want's next step, as a re-offer runs them. A group a known sender's first post
    /// accepts is left to the next re-offer.
    func wantAcceptedPhotos() {
        rewantMissingBlobs(sparing: [])
        stepBlobs()
    }

    // MARK: Collecting

    /// Every blob something here still names: what the rows name (``blobsTheRowsName()``), and the photo every live frame
    /// our custody carries names in the clear (``carriedBlobs()``).
    func referencedBlobs() -> Set<BlobHash> {
        blobsTheRowsName().union(carriedBlobs())
    }

    /// Every blob the rows name: our photo, each peer's photo, shown or advertised, unless it is refused as a photo this
    /// session or its held bytes are over the photo's ceiling (``peerPhotoNamesBlob(_:)``, ADR 2026-10.r88m), every photo a
    /// message in an accepted thread carries, a stranger's room photo only inside the room's bound
    /// (``rowsTaken(_:fetching:)``, knit-ios #21), a deleted message's photo while our custody carries its frame (ADR
    /// 2026-10.u7cq), and an accepted group's decided and shown photos under a peer's photo's rule
    /// (``groupPhotosTheRowsName()``, ADR 2026-11.ra3t). A message request's photo is named by none of them, so bytes an
    /// echo brought for it count toward the echo budget and go on the sweep. Nor is a blocked person's photo by their row
    /// (knit-ios #37): bytes held for it count toward the echo budget and go by the sweep unless something else names them,
    /// and a file of it is not taken in unwanted.
    ///
    /// Every read here is the caller's, made anew on each call: the sweep, ``releaseBlob(_:)``, the echo budget's measure
    /// and a deleted message's release read it inside their store unit, where a failed read, the block list's included,
    /// fails the unit and removes nothing, since outside one it would read as no thread accepted and nobody blocked.
    /// ``receiveFile(_:)`` reads it outside one, where a failed read names less, or more for a blocked row's photo.
    func blobsTheRowsName() -> Set<BlobHash> {
        var named = Set(rowsTaken(stores.messages.allAttachmentRows(), fetching: false).keys)
        for deleted in stores.messages.deletedAttachments() where stores.custody.contains(deleted.id) {
            named.insert(deleted.hash)
        }
        if let own = stores.ownProfile.load().avatarHash {
            named.insert(own)
        }
        let blocked = stores.blocks.blockedNodeIds()
        for peer in stores.peers.allPeers() where !blocked.contains(peer.nodeId) {
            for photo in [peer.avatarHash, peer.advertisedAvatarHash].compactMap(\.self) where peerPhotoNamesBlob(photo) {
                named.insert(photo)
            }
        }
        return named.union(groupPhotosTheRowsName())
    }

    /// The hash each live `chat` frame in our custody names in the clear, whoever sent it: a room post's photo, or a sealed
    /// message's or profile's beside the seal. Kotlin keeps a blob while any carried frame names it (`BlobRepository.kt:100-112`,
    /// `BlobDao.kt:59-67`, at knit-next `cbf2a487`), so after our photo changes we still serve the one our sealed profiles
    /// name for their day. Decoded on demand from at most 1,000 live frames, where Kotlin keeps a column; a failed read reads
    /// as no frame, so the blob goes as before (ADR 2026-10.5sk9's P7c amendment).
    ///
    /// A room post's attachment the room refuses is left out, as Kotlin leaves it out of its carrier column
    /// (`ForwardRepository.kt`, knit-next `eccabcd72`). So is a stranger's room photo the room's bound leaves out of the rows
    /// (``StrangerRoomPhotos``, knit-ios #21), this port's alone: the frame stays carried for six hours, and naming its photo
    /// would keep every one a flood brought in while it was inside the bound, which would then bound nothing.
    func carriedBlobs() -> Set<BlobHash> {
        let leftOut = StrangerRoomPhotos.leftOut(
            Array(stores.messages.allAttachmentRows().values.joined()), isKnown: Acquaintances(reading: self).knows)
        var named: Set<BlobHash> = []
        for carried in stores.custody.liveFrames(now: clock.wallMilliseconds()) where carried.envelope.type == .chat {
            guard let chat = try? ChatContent(decoding: carried.envelope.payload), !RoomAttachments.refuses(carried.envelope, chat),
                !leftOut.contains(ExactKey(carried.envelope.id))
            else {
                continue
            }
            if let text = chat.attachmentHash, let hash = BlobHash(text) {
                named.insert(hash)
            }
        }
        return named
    }

    /// Removes `hash` once nothing names it (`BlobRepository.deleteIfUnreferenced`). A blob not held reads nothing more.
    /// What names it is read inside a store unit, and the blob goes only once that unit commits: outside one a failed
    /// read names nothing, no thread accepted included, and would take a photo a row still shows (knit-ios #21).
    func releaseBlob(_ hash: BlobHash) {
        guard stores.blobs.contains(hash) else {
            return
        }
        let unit = stores.transactor.atomically { () -> Set<BlobHash>? in
            referencedBlobs()
        }
        if case .committed(let named) = unit, !named.contains(hash) {
            stores.blobs.remove(hash)
        }
    }

    /// Removes every blob nothing names, whatever its age (`BlobRepository.deleteOrphans`, at each mesh start). One a live
    /// carried frame names lives until the first sweep after that frame leaves custody: the start sweeps custody first.
    func sweepUnreferencedBlobs() {
        sweepUnnamedBlobs(storedBefore: nil)
    }

    /// Removes the blobs nothing names, stored before `cutoff` on the wall clock, or of any age with none: the start's
    /// sweep, and the 600 s sweep's (knit-ios #20). Android collects orphans only at its mesh start too
    /// (`MeshManager.kt:2756-2758`), so a blob fetched for an asker stayed until Knit next started, which on an iPhone in
    /// the background can be days; the fork review's H3 filled a phone that way.
    ///
    /// The sweep's cutoff is ``BlobExchange/wantMilliseconds``, an echo's life, so an asker whose copy was cut still finds
    /// the blob here at its re-asks. One goes only when, besides:
    /// - no row and no live carried frame names it (``referencedBlobs()``), read with the candidates in one store unit, so
    ///   a read that fails fails the unit and removes nothing, where outside one it would read as nothing named;
    /// - and, read after the unit, nothing here is using it: it is not wanted, not arriving, not queued or streaming to any
    ///   neighbour (a file reads its bytes from the store as it streams), and no ask for it is parked
    ///   (``isBlobInUse(_:)``).
    ///
    /// The removals run once the unit has committed, as a store unit's body leaves a blob's file to the work after it. The
    /// echo budget is weighed afterwards, and the hashes refused for it may be fetched again.
    func sweepUnnamedBlobs(storedBefore cutoff: Int64?) {
        let blobs = stores.blobs
        let unit = stores.transactor.atomically { () -> [BlobHash]? in
            let candidates = cutoff.map { blobs.hashes(storedBefore: $0) } ?? blobs.allHashes()
            guard !candidates.isEmpty else {
                return []
            }
            let named = referencedBlobs()
            return candidates.filter { !named.contains($0) }
        }
        if case .committed(let unnamed) = unit {
            for hash in unnamed where !isBlobInUse(hash) {
                blobs.remove(hash)
            }
        }
        measureEchoBudget()
        blobExchange.echoBudget.forgetRefused()
    }

    /// Whether `hash` is in use here whatever names it: wanted, on its way in, queued or streaming to a neighbour, or with
    /// an ask parked for it.
    func isBlobInUse(_ hash: BlobHash) -> Bool {
        blobExchange.isWanted(hash) || transport.arrivingFileKeys.contains(hash) || blobExchange.parked[hash] != nil
            || neighborIds.contains { transport.isFileInFlight(hash, to: $0) }
    }
}
