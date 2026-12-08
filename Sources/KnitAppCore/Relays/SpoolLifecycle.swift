public import KnitMesh
public import KnitWire

/// Where the app's scene stands, as SwiftUI's `ScenePhase` says it.
public enum AppPhase: Sendable, Equatable {
    /// Gone from the screen: iOS may suspend Knit.
    case background
    /// On screen under Control Center, an alert or the app switcher.
    case inactive
    /// At the front.
    case active
}

/// When the spool runs (ADR 2026-11.adrq, P6 and G3a): in full at the front with the gate open, draining for a bounded time
/// as Knit leaves the front, and in a bounded window while iOS grants a background refresh. A pure value: what the one serial
/// stream into the mesh (``MeshPhases``) folds each input into, in order.
///
/// - **What it wants:** `wanted = gate && (foreground || refreshing)`. `foreground` starts `false` (a launch, Bluetooth's
///   restoration in the background among them, has no scene yet), turns `true` on ``AppPhase/active``, `false` on
///   ``AppPhase/background``, and stays on ``AppPhase/inactive``, so Control Center or an alert over Knit keeps the sockets.
///   `refreshing` is a background refresh iOS granted, from its start to its end or expiry.
/// - **What it told the plane** (``mode``), so each step comes on an edge alone: a full run at the front; a drain when a full
///   run leaves the front, which ends once the plane is quiet or its time is up; a window when the gate and a refresh want the
///   spool away from the front, which dials each relay once and ends the same way; and a pause when the gate closes, a
///   refresh ends its own window, or the background task covering a drain expires. The plane may end a drain or a window by itself, so the
///   mode can read one after the plane has paused: every step it then sends is one a paused plane takes as it should.
/// - **The links hear the scene alone.** Only ``Input/launched(background:)`` and ``Input/scene(_:)`` tell the links whether
///   Knit is in the background: a refresh or an expiry never does, so neither restarts the links' seeking spell (ADR
///   2026-10.mueg).
public struct SpoolLifecycle: Sendable, Equatable {
    /// What the stream carries in.
    public enum Input: Sendable, Equatable {
        /// The environment started, in the background or not: the links hear it, the spool does not.
        case launched(background: Bool)
        /// The scene moved to `phase`.
        case scene(AppPhase)
        /// The gate (a build that carries relays, the switch on, the consent current) opened or closed.
        case gate(Bool)
        /// A background refresh iOS granted began (`true`) or ended (`false`).
        case refresh(Bool)
        /// The background task that covers a drain ran out: pause now.
        case backgroundExpired
        /// Carry `handle` at `url` from now on.
        case add(SpoolRelayHandle, AcceptedSpoolURL)
        /// Drop `handle`.
        case remove(SpoolRelayHandle)
    }

    /// What the mesh is told, in order.
    public enum Step: Sendable, Equatable {
        case background(Bool)
        case pause
        case resume
        /// Keep the open sessions until the plane is quiet or the drain's time is up, then pause.
        case drain
        /// From a paused or draining plane: dial each relay once, sync, and pause when quiet or the window's time is up.
        case resumeWindow
        case add(SpoolRelayHandle, AcceptedSpoolURL)
        case remove(SpoolRelayHandle)
    }

    /// What the plane was last told to do.
    public enum Mode: Sendable, Equatable {
        case paused
        case full
        case draining
        case window
    }

    /// Whether the gate is open.
    public private(set) var gate = false
    /// Whether the scene is at the front, or under something that keeps it on screen.
    public private(set) var foreground = false
    /// Whether a background refresh iOS granted is running.
    public private(set) var refreshing = false
    /// What the plane was last told to do.
    public private(set) var mode = Mode.paused

    /// A lifecycle before any scene: paused.
    public init() {
        // Nothing wanted until a scene comes to the front, or a refresh begins, with the gate open.
    }

    /// Whether the spool should run, in full or in a window.
    public var wanted: Bool { gate && (foreground || refreshing) }

    /// Folds `input` in and answers what the mesh is told, in order.
    public mutating func apply(_ input: Input) -> [Step] {
        switch input {
        case .launched(let background):
            return [.background(background)]
        case .scene(let phase):
            return [.background(phase == .background)] + scene(phase)
        case .gate(let open):
            gate = open
            return open ? opened() : stop(unless: .paused)
        case .refresh(let on):
            refreshing = on
            if on {
                return window()
            }
            // Only the window this refresh opened ends with it: a drain the user began by leaving the front keeps its time.
            return foreground ? [] : stop(unless: .paused, .full, .draining)
        case .backgroundExpired:
            return foreground || mode != .draining ? [] : stop(unless: .paused)
        case .add(let handle, let url):
            return [.add(handle, url)]
        case .remove(let handle):
            return [.remove(handle)]
        }
    }

    private mutating func scene(_ phase: AppPhase) -> [Step] {
        switch phase {
        case .active:
            foreground = true
            return full()
        case .background:
            foreground = false
            guard mode == .full else {
                return []
            }
            // A full run leaving the front drains, whether or not a refresh runs: the drain bounds it either way.
            mode = .draining
            return [.drain]
        case .inactive:
            return []
        }
    }

    /// The gate opened: a full run at the front, a window away from it while a refresh runs.
    private mutating func opened() -> [Step] {
        foreground ? full() : window()
    }

    private mutating func full() -> [Step] {
        guard gate, mode != .full else {
            return []
        }
        mode = .full
        return [.resume]
    }

    private mutating func window() -> [Step] {
        guard gate, refreshing, !foreground, mode == .paused || mode == .draining else {
            return []
        }
        mode = .window
        return [.resumeWindow]
    }

    /// A pause, unless the plane was last told one of `kept`.
    private mutating func stop(unless kept: Mode...) -> [Step] {
        guard !kept.contains(mode) else {
            return []
        }
        mode = .paused
        return [.pause]
    }
}
