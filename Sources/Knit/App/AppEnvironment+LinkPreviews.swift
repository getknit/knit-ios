#if os(iOS)
    import KnitAppCore
    import KnitMesh

    extension AppEnvironment {
        /// Link previews, in every build since the maintainer approved them for the store (ADR 2026-11.hcvg, ADR
        /// 2026-11.j45a). The setting starts off, and nothing connects over IP until it is on and a link rests in a draft.
        /// The signed profile claims `CAP_LINK_PREVIEW` wherever this is built, so an Android phone attaches a card to a DM
        /// or a group toward us.
        static func linkPreviews(log: any KnitLog) -> LinkPreviews {
            let gate = PathInternetGate()
            let clock = SystemClock()
            let service = LinkPreviewService(
                gate: gate,
                // The composition root names the transport; the loading itself stays in LinkPreviews/.
                // swiftlint:disable:next seam_url_loading
                fetcher: PreviewWalk(transport: URLSessionTransport(), resolver: DarwinHostResolver()),
                shrink: { await CardPictureMaker.shrink($0) },
                charsets: { CoreCharsets.decode($0, $1) },
                now: { clock.wallMilliseconds() },
                sleep: { try await Task.sleep(for: $0) },
                // The host alone, never the address: a log line can be shared.
                log: { log.log(.info, "link preview: \($0)") }
            )
            return LinkPreviews(service: service, gate: gate)
        }
    }
#endif
