import Foundation

#if os(Linux) || os(macOS)
    import Dispatch
    import KnitControl
    import KnitCrypto
    import KnitMesh
    import KnitPeer
    import KnitWire
    import KnitSync
    #if os(Linux)
        import Glibc
    #endif

    /// `knit-peer`: a headless Knit node. On Linux its radio is a BlueZ adapter found by its address, never the
    /// maintainer's unshared (`.agents/context/linux-peer.md`); on a Mac it is CoreBluetooth, the iPhone's own radio
    /// (``PeerHost``).
    @main
    internal enum KnitPeerMain {
        // The @main attribute calls it, which `swiftlint analyze` does not see.
        // swiftlint:disable:next unused_declaration
        static func main() async {
            let command: PeerCommand
            do {
                command = try PeerCommand.parse(Array(CommandLine.arguments.dropFirst()), environment: ProcessInfo.processInfo.environment)
            } catch {
                Lines.error.write(PeerCommand.usage)
                fail("\(error)")
            }
            switch command {
            case .help:
                Lines.output.write(PeerCommand.usage)
            case .keygen(let options):
                keygen(options)
            case .scan(let options):
                let host: any PeerRadioHost.Type = PeerHost.self
                await host.scan(options)
            case .stranger(let options):
                let host: any PeerRadioHost.Type = PeerHost.self
                await host.stranger(options)
            case .run(let options):
                await run(options)
            }
        }

        private static func keygen(_ options: KeygenOptions) {
            do {
                let keys = try KeyGen.identity(in: options.window)
                try PeerState(directory: options.stateDirectory).replaceIdentity(with: keys)
                let reply: JSONValue = [
                    "reply": "keygen", "ok": true, "nodeId": .string(keys.nodeId.string), "state": .string(options.stateDirectory),
                ]
                Lines.output.write(reply.line)
            } catch {
                fail("keygen failed: \(error)")
            }
        }

        private static func run(_ options: RunOptions) async {
            let log: any KnitLog =
                options.logLevel.flatMap(JSONLinesLog.level(named:)).map { level in
                    JSONLinesLog(threshold: level, clock: SystemClock(), write: Lines.error.write)
                }
                ?? SilentLog()
            let kind: any PeerRadioHost.Type = PeerHost.self
            let host: any PeerRadioHost
            do {
                host = try kind.init(options, log: log)
            } catch {
                fail("refusing to start: \(error)")
            }
            var links = LinkManager.Configuration()
            if let floor = options.rssiFloor {
                links.promotion.rssiFloor = Double(floor)
                log.log(.info, "promotion floor loosened to \(floor) dBm for development; Android's is -90")
            }
            links.feedWindow = options.feedWindow
            // The writer's gate is always open, as in a debug build, and `--blind` sets the runtime switch, which `advert`
            // turns over the control lines; a rotation re-serves nothing on BlueZ, whose characteristic answers each read
            // with the advert of the moment (ADR 2026-11.prsp, "Two gates").
            links.blindsAdvert = true
            links.blindSwitchOn = options.blind
            if options.blind {
                log.log(.info, "airing a rotating tag in place of the node id (--blind)")
            }
            if let only = options.onlyLinks {
                links.onlyLinks = only
                log.log(.info, "only linking \(only.map(\.string).sorted().joined(separator: ", ")), a test switch")
                log.log(.info, "dialing no blinded advert until a presence key, claim or hint names one of them (--only-link)")
            }
            if !options.feedWindow {
                log.log(.info, "files paced and reported every 2 s, the window off for an A/B (--feed pace)")
            }
            let (radio, flood) = flooding(host.radio, options, log: log)
            let node = makeNode(options, host: host, radio: radio, links: links, log: log)
            let signals = stopOnSignals(node, host)
            if let seal = LinkManager.SealSwitch(rawValue: options.sealSwitch), seal != .on {
                await node.setSealSwitch(seal)
                log.log(.info, "seal switch \(seal.rawValue): a trial's switch (--seal)")
            }
            await node.start(name: options.name)
            for await line in StandardInput.lines() where !line.isEmpty {
                guard await node.handle(line) else {
                    break
                }
            }
            flood?.cancel()
            await node.stop()
            await host.shutdown()
            for source in signals {
                source.cancel()
            }
        }

        /// How often `--flood` writes its share of the rate.
        private static let floodTickMilliseconds: Int64 = 100
        private static let millisecondsPerSecond: Int64 = 1000
        private static let attosecondsPerMillisecond: Int64 = 1_000_000_000_000_000

        /// `radio`, or with `--flood` the radio wrapped to flood every live link, and the task that drives it each
        /// ``floodTickMilliseconds`` by the time that really passed (``FloodRadio``).
        private static func flooding(_ radio: any Radio, _ options: RunOptions, log: any KnitLog) -> (any Radio, Task<Void, Never>?) {
            guard let rate = options.floodBytesPerSecond else {
                return (radio, nil)
            }
            let flood = FloodRadio(wrapping: radio, bytesPerSecond: rate)
            log.log(.info, "flooding every live link with \(rate) bytes a second of undecodable frames: a trial's switch")
            let ticks = Task {
                let clock = ContinuousClock()
                var last = clock.now
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(floodTickMilliseconds), clock: clock)
                    let now = clock.now
                    let (seconds, attoseconds) = (now - last).components
                    last = now
                    flood.tick(milliseconds: seconds * millisecondsPerSecond + attoseconds / attosecondsPerMillisecond)
                }
            }
            return (flood, ticks)
        }

        /// The node, on the identity and profile kept in the state directory, with everything else in memory. With
        /// the ratchet on, as it is unless `--no-ratchet`, the prekeys kept beside the identity too (ADR 2026-10.5sk9).
        private static func makeNode(
            _ options: RunOptions,
            host: any PeerRadioHost,
            radio: any Radio,
            links: LinkManager.Configuration,
            log: any KnitLog
        ) -> PeerNode {
            let state = PeerState(directory: options.stateDirectory)
            let identity: IdentityKeys.Loaded
            do {
                identity = try state.loadIdentity()
            } catch {
                fail("cannot load the identity in \(options.stateDirectory): \(error)")
            }
            let prekeys: PrekeyRing?
            // One gate for the ring and the mesh: the OS's, always open on Linux (the `pqxdh` contract, §2).
            let postQuantumGate = PostQuantumGate.system
            do {
                // Read only: the start mints the first one into the identity's file, and publishes it.
                prekeys = options.ratchet ? try state.loadPrekeys(for: identity.keys, postQuantumGate: postQuantumGate) : nil
            } catch {
                fail("cannot load the prekeys in \(options.stateDirectory): \(error)")
            }
            // The profile's file joins the memory stores' unit, which puts it back with them when a unit is undone.
            let stores: MeshStores
            let nodeRadio: any Radio
            let lying: PeerLyingParts?
            if options.lying {
                // Outermost, over the host's radio and any flood; the profile's store wrapped before the memory stores, so
                // their unit checkpoints it through the wrapper (`PeerLyingParts.wrapping`).
                let wrapped = PeerLyingParts.wrapping(
                    radio,
                    profileStore: state.profileStore(),
                    localId: identity.keys.nodeId,
                    stateDirectory: state.directory,
                    random: SystemRandomNumberGenerator(),
                    log: log
                )
                (lying, stores, nodeRadio) = (wrapped.parts, wrapped.stores, wrapped.parts.radio)
                log.log(.info, "lying: the lying commands take, a trial's switch (--lying); every lie starts unset")
            } else {
                (lying, stores, nodeRadio) = (nil, MeshStores.inMemory(ownProfileStore: state.profileStore()), radio)
            }
            return PeerNode(
                identity: identity.keys,
                prekeys: prekeys,
                ratchet: options.ratchet,
                postQuantum: options.postQuantum,
                postQuantumGate: postQuantumGate,
                presenceKeys: options.presenceKeys,
                stores: stores,
                radio: nodeRadio,
                radioProfile: host.profile,
                clock: SystemClock(),
                random: SystemRandomNumberGenerator(),
                linkConfiguration: links,
                log: log,
                avatarPath: state.avatarPath,
                // Every start, with --lying or not, publishes an honest profile over a lie the last run left set.
                stateDirectory: state.directory,
                lying: lying,
                output: Lines.output.write
            )
        }

        /// Stops cleanly on `SIGINT` and `SIGTERM`: the advert is withdrawn and every link closed before the exit.
        private static func stopOnSignals(_ node: PeerNode, _ host: any PeerRadioHost) -> [any DispatchSourceSignal] {
            [SIGINT, SIGTERM].map { number in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler {
                    Task {
                        await node.stop()
                        await host.shutdown()
                        exit(0)
                    }
                }
                source.resume()
                return source
            }
        }

        static func fail(_ message: String) -> Never {
            Lines.error.write(JSONValue.object(["log": "error", "message": .string(message)]).line)
            exit(1)
        }
    }

    /// Standard output or standard error, written one whole line at a time whoever writes.
    internal final class Lines: Sendable {
        static let output = Lines(FileHandle.standardOutput)
        static let error = Lines(FileHandle.standardError)

        private let handle: Lock<FileHandle>

        private init(_ handle: FileHandle) {
            self.handle = Lock(handle)
        }

        /// Writes `line`, or loses it. `FileHandle.write(_: Data)` traps on any error, and a failed write to the log
        /// file took both peers of an interop run down mid-line on 2026-09-25: the node must outlive its log.
        @Sendable
        func write(_ line: String) {
            handle.withLock { try? $0.write(contentsOf: Data((line + "\n").utf8)) }
        }
    }

    /// Standard input as lines, read on a thread of their own so the mesh never waits on the terminal.
    ///
    /// It reads file descriptor 0 with `read(2)` rather than through stdio: a thread blocked in `readLine()` holds
    /// stdin's `FILE` lock, and `exit()` then waits for it forever while it flushes every stream.
    internal enum StandardInput {
        private static let chunk = 4096
        private static let newline = UInt8(ascii: "\n")

        static func lines() -> AsyncStream<String> {
            let (lines, continuation) = AsyncStream<String>.makeStream()
            let reader = Thread {
                var pending: [UInt8] = []
                var buffer = [UInt8](repeating: 0, count: chunk)
                while true {
                    let count = read(STDIN_FILENO, &buffer, chunk)
                    if count < 0, errno == EINTR {
                        continue
                    }
                    guard count > 0 else {
                        break
                    }
                    pending += buffer[0..<count]
                    while let end = pending.firstIndex(of: newline) {
                        // A control line is JSON, so a malformed byte only makes a line that fails to parse.
                        // swiftlint:disable:next optional_data_string_conversion
                        continuation.yield(String(decoding: pending[..<end], as: UTF8.self))
                        pending.removeSubrange(...end)
                    }
                }
                if !pending.isEmpty {
                    // swiftlint:disable:next optional_data_string_conversion
                    continuation.yield(String(decoding: pending, as: UTF8.self))
                }
                continuation.finish()
            }
            reader.name = "knit-peer-stdin"
            reader.start()
            return lines
        }
    }
#else
    @main
    internal enum KnitPeerMain {
        static func main() {
            FileHandle.standardError.write(Data("knit-peer needs BlueZ on Linux or CoreBluetooth on a Mac.\n".utf8))
            exit(1)
        }
    }
#endif
