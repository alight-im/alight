import DocKit

/// Navigation for the `IP` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "IP decision shard", path: "tarwin/decisions/shards/ip")
enum DecisionShardIP {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("IP decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 101 Tarwin implementation decision pages whose identifier prefix is IP.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "IP-102", destination: "doc:tarwin/decisions/ip/ip-102-early-service-bootstrap-channel-pair-ownership-is-30f8cbcc").docListItem()

        DocLink(title: "IP-001", destination: "doc:tarwin/decisions/ip/ip-001-the-kernel-portwait-syscall-returns-busy-on-a-b1e336f0").docListItem()

        DocLink(title: "IP-002", destination: "doc:tarwin/decisions/ip/ip-002-port-wait-with-max-0-is-invalidargument-c3c2051e").docListItem()

        DocLink(title: "IP-003", destination: "doc:tarwin/decisions/ip/ip-003-synchronous-ipc-direct-switching-is-a-small-scheduler-6bba555e").docListItem()

        DocLink(title: "IP-004", destination: "doc:tarwin/decisions/ip/ip-004-launcher-startup-preloads-require-transfer-on-every-source-522307d2").docListItem()

        DocLink(title: "IP-005", destination: "doc:tarwin/decisions/ip/ip-005-asynchronous-channel-call-matching-is-a-bounded-per-fb91f191").docListItem()

        DocLink(title: "IP-006", destination: "doc:tarwin/decisions/ip/ip-006-a-service-object-and-its-channel-binding-are-110d45e8").docListItem()

        DocLink(title: "IP-007", destination: "doc:tarwin/decisions/ip/ip-007-service-waiters-are-kept-in-a-bounded-per-479777ce").docListItem()

        DocLink(title: "IP-008", destination: "doc:tarwin/decisions/ip/ip-008-active-synchronous-calls-occupy-a-bounded-fixed-table-46fd5149").docListItem()

        DocLink(title: "IP-009", destination: "doc:tarwin/decisions/ip/ip-009-private-service-receive-and-service-reply-both-use-7ed0eeb9").docListItem()

        DocLink(title: "IP-010", destination: "doc:tarwin/decisions/ip/ip-010-large-channel-payloads-use-a-memory-manager-capture-52041010").docListItem()

        DocLink(title: "IP-011", destination: "doc:tarwin/decisions/ip/ip-011-a-port-submission-record-is-eight-little-endian-e0ce4050").docListItem()

        DocLink(title: "IP-012", destination: "doc:tarwin/decisions/ip/ip-012-service-objects-are-minted-and-indexed-by-fixed-b33afb00").docListItem()

        DocLink(title: "IP-013", destination: "doc:tarwin/decisions/ip/ip-013-signal-waits-and-timer-armings-submitted-through-a-5c388b17").docListItem()

        DocLink(title: "IP-014", destination: "doc:tarwin/decisions/ip/ip-014-every-consumed-namespace-zero-ring-submission-either-moves-251e0f53").docListItem()

        DocLink(title: "IP-015", destination: "doc:tarwin/decisions/ip/ip-015-ring-capture-receives-the-submitting-process-s-handle-65328fdb").docListItem()

        DocLink(title: "IP-016", destination: "doc:tarwin/decisions/ip/ip-016-servicewaiters-indexes-its-fixed-slots-by-both-service-87943668").docListItem()

        DocLink(title: "IP-017", destination: "doc:tarwin/decisions/ip/ip-017-continuous-ring-polling-is-a-kernel-internal-portobject-e0060dc9").docListItem()

        DocLink(title: "IP-018", destination: "doc:tarwin/decisions/ip/ip-018-completionport-cancellation-uses-two-intrusive-hash-d32f2896").docListItem()

        DocLink(title: "IP-019", destination: "doc:tarwin/decisions/ip/ip-019-activeservicecalls-embeds-transaction-endpoint-and-server-5b5543b6").docListItem()

        DocLink(title: "IP-020", destination: "doc:tarwin/decisions/ip/ip-020-servicetransactiontable-embeds-transaction-and-exact-port-10ba5929").docListItem()

        DocLink(title: "IP-021", destination: "doc:tarwin/decisions/ip/ip-021-servicebindingtable-embeds-its-exact-endpoint-hash-chain-01503b06").docListItem()

        DocLink(title: "IP-022", destination: "doc:tarwin/decisions/ip/ip-022-activeservicecalls-submittracked-is-the-only-direct-1bf660ec").docListItem()

        DocLink(title: "IP-023", destination: "doc:tarwin/decisions/ip/ip-023-channel-queue-depth-is-a-property-of-the-b724747c").docListItem()

        DocLink(title: "IP-024", destination: "doc:tarwin/decisions/ip/ip-024-service-receive-and-service-reply-require-a-nonzero-29657f0b").docListItem()

        DocLink(title: "IP-025", destination: "doc:tarwin/decisions/ip/ip-025-servicetransactiontable-also-links-every-live-asynchronous-bf5d9d74").docListItem()

        DocLink(title: "IP-026", destination: "doc:tarwin/decisions/ip/ip-026-activeservicecalls-also-embeds-a-binary-deadline-heap-in-884b5417").docListItem()

        DocLink(title: "IP-027", destination: "doc:tarwin/decisions/ip/ip-027-signalregistry-embeds-exact-koid-hash-chains-bucket-heads-84c46784").docListItem()

        DocLink(title: "IP-028", destination: "doc:tarwin/decisions/ip/ip-028-timertable-embeds-exact-koid-object-chains-a-registration-cc14d25a").docListItem()

        DocLink(title: "IP-029", destination: "doc:tarwin/decisions/ip/ip-029-portoperation-carries-an-opaque-fixed-backend-attachment-110cc08e").docListItem()

        DocLink(title: "IP-030", destination: "doc:tarwin/decisions/ip/ip-030-copy-on-write-capture-reports-user-memory-faults-544b5770").docListItem()

        DocLink(title: "IP-031", destination: "doc:tarwin/decisions/ip/ip-031-asynchronous-channel-call-transaction-state-is-reserved-4bb7e111").docListItem()

        DocLink(title: "IP-032", destination: "doc:tarwin/decisions/ip/ip-032-the-kernel-recognizes-a-service-error-reply-only-c147fa93").docListItem()

        DocLink(title: "IP-033", destination: "doc:tarwin/decisions/ip/ip-033-terminal-asynchronous-channel-call-completions-use-kernel-ec09f0f3").docListItem()

        DocLink(title: "IP-034", destination: "doc:tarwin/decisions/ip/ip-034-matched-service-responses-move-handles-directly-from-the-a89173c4").docListItem()

        DocLink(title: "IP-035", destination: "doc:tarwin/decisions/ip/ip-035-timer-object-tables-keep-exact-deadlines-and-slack-6ed5bbda").docListItem()

        DocLink(title: "IP-036", destination: "doc:tarwin/decisions/ip/ip-036-the-direct-synchronous-ipc-fast-path-validates-the-dbb59579").docListItem()

        DocLink(title: "IP-037", destination: "doc:tarwin/decisions/ip/ip-037-an-asynchronous-response-that-matches-a-transaction-whose-a994b0cf").docListItem()

        DocLink(title: "IP-038", destination: "doc:tarwin/decisions/ip/ip-038-ring-channel-call-submission-treats-a-full-fixed-ae2fc24f").docListItem()

        DocLink(title: "IP-039", destination: "doc:tarwin/decisions/ip/ip-039-ring-channel-call-response-matching-validates-the-432a73c0").docListItem()

        DocLink(title: "IP-040", destination: "doc:tarwin/decisions/ip/ip-040-queued-service-receive-admits-only-a-nonzero-transaction-e10b77bb").docListItem()

        DocLink(title: "IP-041", destination: "doc:tarwin/decisions/ip/ip-041-service-call-submission-validates-the-complete-nonzero-1c5cfdea").docListItem()

        DocLink(title: "IP-042", destination: "doc:tarwin/decisions/ip/ip-042-service-call-submission-proves-both-that-the-service-0e4c8a67").docListItem()

        DocLink(title: "IP-043", destination: "doc:tarwin/decisions/ip/ip-043-ip-042-supersedes-ip-041-s-oversized-only-05b8cad1").docListItem()

        DocLink(title: "IP-044", destination: "doc:tarwin/decisions/ip/ip-044-withdrawn-see-ip-059-it-read-indices-increase-ddd867a8").docListItem()

        DocLink(title: "IP-045", destination: "doc:tarwin/decisions/ip/ip-045-a-direct-service-reply-that-observes-an-already-fadd0b6d").docListItem()

        DocLink(title: "IP-046", destination: "doc:tarwin/decisions/ip/ip-046-train-private-ring-backed-port-create-reuses-the-8eeb8b3e").docListItem()

        DocLink(title: "IP-047", destination: "doc:tarwin/decisions/ip/ip-047-ringmapping-admits-only-64-byte-entries-because-it-cc0cfed6").docListItem()

        DocLink(title: "IP-048", destination: "doc:tarwin/decisions/ip/ip-048-a-direct-service-reply-first-uses-the-per-a2d02164").docListItem()

        DocLink(title: "IP-049", destination: "doc:tarwin/decisions/ip/ip-049-receivers-parked-in-service-receive-are-additionally-2d52bca9").docListItem()

        DocLink(title: "IP-050", destination: "doc:tarwin/decisions/ip/ip-050-a-blocking-channel-call-whose-request-went-through-cb3b88c6").docListItem()

        DocLink(title: "IP-051", destination: "doc:tarwin/decisions/ip/ip-051-a-thread-blocked-on-a-port-lends-its-c21c2601").docListItem()

        DocLink(title: "IP-052", destination: "doc:tarwin/decisions/ip/ip-052-every-fixed-slot-ipc-table-chooses-a-chain-899494b5").docListItem()

        DocLink(title: "IP-053", destination: "doc:tarwin/decisions/ip/ip-053-dedicated-ring-polling-is-three-pieces-ringpolldirectory-80eccead").docListItem()

        DocLink(title: "IP-054", destination: "doc:tarwin/decisions/ip/ip-054-the-channel-call-system-call-public-call-2-f0610b1b").docListItem()

        DocLink(title: "IP-055", destination: "doc:tarwin/decisions/ip/ip-055-a-port-submission-ring-carries-every-asynchronous-system-8a5bed73").docListItem()

        DocLink(title: "IP-056", destination: "doc:tarwin/decisions/ip/ip-056-channel-call-is-one-public-call-with-two-035697fc").docListItem()

        DocLink(title: "IP-057", destination: "doc:tarwin/decisions/ip/ip-057-the-native-kernel-s-channel-objects-are-owned-c195cc20").docListItem()

        DocLink(title: "IP-058", destination: "doc:tarwin/decisions/ip/ip-058-tarwinipckernel-also-owns-the-native-kernel-s-completion-243cea49").docListItem()

        DocLink(title: "IP-059", destination: "doc:tarwin/decisions/ip/ip-059-ring-indices-are-compared-only-by-32-bit-b659fca7").docListItem()

        DocLink(title: "IP-060", destination: "doc:tarwin/decisions/ip/ip-060-ring-backed-ports-of-the-native-kernel-are-d62563c6").docListItem()

        DocLink(title: "IP-061", destination: "doc:tarwin/decisions/ip/ip-061-the-native-kernel-s-synchronous-calls-are-owned-d9b5aae6").docListItem()

        DocLink(title: "IP-062", destination: "doc:tarwin/decisions/ip/ip-062-a-service-is-bound-to-a-channel-end-abe63272").docListItem()

        DocLink(title: "IP-063", destination: "doc:tarwin/decisions/ip/ip-063-when-an-end-of-a-channel-closes-the-59d1d1c9").docListItem()

        DocLink(title: "IP-064", destination: "doc:tarwin/decisions/ip/ip-064-blockingchannelcall-start-activeservicecalls-submittracked-f0e46a46").docListItem()

        DocLink(title: "IP-065", destination: "doc:tarwin/decisions/ip/ip-065-the-direct-path-takes-the-other-process-s-9b93d82e").docListItem()

        DocLink(title: "IP-066", destination: "doc:tarwin/decisions/ip/ip-066-kernelservicecontext-tarwin-ipc-kernel-is-the-kernel-s-dfd153e4").docListItem()

        DocLink(title: "IP-067", destination: "doc:tarwin/decisions/ip/ip-067-the-machine-below-kernelservicecontext-is-6447fa20").docListItem()

        DocLink(title: "IP-068", destination: "doc:tarwin/decisions/ip/ip-068-the-per-thread-message-area-of-16-4-66d1687d").docListItem()

        DocLink(title: "IP-069", destination: "doc:tarwin/decisions/ip/ip-069-a-caller-whose-call-was-queued-no-donation-204471f0").docListItem()

        DocLink(title: "IP-070", destination: "doc:tarwin/decisions/ip/ip-070-serviceparking-the-directory-of-parked-receivers-and-in-7d979418").docListItem()

        DocLink(title: "IP-071", destination: "doc:tarwin/decisions/ip/ip-071-a-timer-object-keeps-the-clock-timer-create-95d882d5").docListItem()

        DocLink(title: "IP-072", destination: "doc:tarwin/decisions/ip/ip-072-tarwinipckernel-owns-the-native-kernel-s-asynchronous-c36c0efc").docListItem()

        DocLink(title: "IP-073", destination: "doc:tarwin/decisions/ip/ip-073-tarwinipckernel-owns-the-native-kernel-s-timer-objects-bbd19977").docListItem()

        DocLink(title: "IP-074", destination: "doc:tarwin/decisions/ip/ip-074-signal-waits-and-timers-a-port-s-submission-27edf652").docListItem()

        DocLink(title: "IP-075", destination: "doc:tarwin/decisions/ip/ip-075-the-native-kernel-cancels-the-asynchronous-operations-of-2c9e05db").docListItem()

        DocLink(title: "IP-076", destination: "doc:tarwin/decisions/ip/ip-076-channel-write-and-channel-read-records-of-a-06039430").docListItem()

        DocLink(title: "IP-077", destination: "doc:tarwin/decisions/ip/ip-077-the-asynchronous-channel-call-transactions-of-the-native-c8ad1df6").docListItem()

        DocLink(title: "IP-078", destination: "doc:tarwin/decisions/ip/ip-078-the-native-kernel-joins-asynchronous-channel-call-the-f3fca1f1").docListItem()

        DocLink(title: "IP-079", destination: "doc:tarwin/decisions/ip/ip-079-in-the-native-kernel-a-channel-message-s-8f6189d8").docListItem()

        DocLink(title: "IP-080", destination: "doc:tarwin/decisions/ip/ip-080-in-the-native-kernel-the-handles-of-a-c847e123").docListItem()

        DocLink(title: "IP-081", destination: "doc:tarwin/decisions/ip/ip-081-section-34-2-gates-the-ipc-round-trip-02b5bcb8").docListItem()

        DocLink(title: "IP-082", destination: "doc:tarwin/decisions/ip/ip-082-section-16-4-gives-a-server-service-receive-9602c1fc").docListItem()

        DocLink(title: "IP-083", destination: "doc:tarwin/decisions/ip/ip-083-section-10-5-rule-1-puts-a-port-07a27640").docListItem()

        DocLink(title: "IP-084", destination: "doc:tarwin/decisions/ip/ip-084-section-10-5-rule-2-gives-a-system-57f02435").docListItem()

        DocLink(title: "IP-085", destination: "doc:tarwin/decisions/ip/ip-085-the-ipc-boundary-s-fused-server-reply-is-9ce2fd45").docListItem()

        DocLink(title: "IP-086", destination: "doc:tarwin/decisions/ip/ip-086-a-synchronous-service-message-carries-its-original-user-40e45f7b").docListItem()

        DocLink(title: "IP-087", destination: "doc:tarwin/decisions/ip/ip-087-a-synchronous-service-message-whose-payload-is-eligible-d27ebcf9").docListItem()

        DocLink(title: "IP-088", destination: "doc:tarwin/decisions/ip/ip-088-tarwinschedkernel-kerneldirectcpu-is-the-production-58cf8e0b").docListItem()

        DocLink(title: "IP-089", destination: "doc:tarwin/decisions/ip/ip-089-kernelscheduler-serviceoncpu-tarwin-ipc-kernel-sources-d11a8792").docListItem()

        DocLink(title: "IP-090", destination: "doc:tarwin/decisions/ip/ip-090-the-synchronous-message-area-of-a-thread-is-7db0a9dc").docListItem()

        DocLink(title: "IP-091", destination: "doc:tarwin/decisions/ip/ip-091-kernel-observer-list-slab-positions-are-initialized-once-3c382675").docListItem()

        DocLink(title: "IP-093", destination: "doc:tarwin/decisions/ip/ip-093-service-waiter-slots-are-initialized-once-by-their-8e989c8d").docListItem()

        DocLink(title: "IP-094", destination: "doc:tarwin/decisions/ip/ip-094-observer-wait-slots-form-one-pinned-slab-subdivided-d828194c").docListItem()

        DocLink(title: "IP-095", destination: "doc:tarwin/decisions/ip/ip-095-the-kernel-s-registry-of-the-services-it-d9a82ef0").docListItem()

        DocLink(title: "IP-096", destination: "doc:tarwin/decisions/ip/ip-096-how-the-early-services-are-wired-to-one-6edc69c9").docListItem()

        DocLink(title: "IP-097", destination: "doc:tarwin/decisions/ip/ip-097-one-early-service-s-boot-sequence-earlyserviceboot-is-66b80790").docListItem()

        DocLink(title: "IP-098", destination: "doc:tarwin/decisions/ip/ip-098-boot-service-duplicate-refusal-applies-to-live-9655aab5").docListItem()

        DocLink(title: "IP-099", destination: "doc:tarwin/decisions/ip/ip-099-oversized-payload-planning-in-tarwin-ipc-large-uses-0c93fc79").docListItem()

        DocLink(title: "IP-100", destination: "doc:tarwin/decisions/ip/ip-100-a-synchronous-ipc-operation-that-may-park-or-1153cba5").docListItem()

        DocLink(title: "IP-101", destination: "doc:tarwin/decisions/ip/ip-101-boot-service-registration-refuses-a-process-or-endpoint-5de59b1e").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
