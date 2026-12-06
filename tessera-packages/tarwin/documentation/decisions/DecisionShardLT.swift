import DocKit

/// Navigation for the `LT` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "LT decision shard", path: "tarwin/decisions/shards/lt")
enum DecisionShardLT {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("LT decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 69 Tarwin implementation decision pages whose identifier prefix is LT.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "LT-056", destination: "doc:tarwin/decisions/lt/lt-056-the-five-train-private-workinterval-calls-of-ex-761a0a4b").docListItem()

        DocLink(title: "LT-057", destination: "doc:tarwin/decisions/lt/lt-057-power-sleep-is-exposed-from-libtesseranative-as-powersleep-3c049087").docListItem()

        DocLink(title: "LT-001", destination: "doc:tarwin/decisions/lt/lt-001-the-31-surface-is-one-generic-value-libtessera-4fda3082").docListItem()

        DocLink(title: "LT-002", destination: "doc:tarwin/decisions/lt/lt-002-argument-words-are-sent-in-the-order-of-22399c8f").docListItem()

        DocLink(title: "LT-003", destination: "doc:tarwin/decisions/lt/lt-003-the-object-info-topic-word-is-the-9-740570c9").docListItem()

        DocLink(title: "LT-004", destination: "doc:tarwin/decisions/lt/lt-004-grant-picker-authorization-and-settings-calls-send-a-6e0d7157").docListItem()

        DocLink(title: "LT-005", destination: "doc:tarwin/decisions/lt/lt-005-per-thread-random-generators-use-the-seed-form-01b49d1a").docListItem()

        DocLink(title: "LT-006", destination: "doc:tarwin/decisions/lt/lt-006-paths-are-checked-in-libtessera-before-entering-the-a7af9c62").docListItem()

        DocLink(title: "LT-007", destination: "doc:tarwin/decisions/lt/lt-007-log-write-cuts-a-message-longer-than-the-c6226d9e").docListItem()

        DocLink(title: "LT-008", destination: "doc:tarwin/decisions/lt/lt-008-arguments-that-can-never-succeed-are-refused-before-c7e0dd7c").docListItem()

        DocLink(title: "LT-009", destination: "doc:tarwin/decisions/lt/lt-009-the-time-page-and-the-power-page-are-865f343c").docListItem()

        DocLink(title: "LT-010", destination: "doc:tarwin/decisions/lt/lt-010-the-owner-lock-keeps-the-owner-s-thread-fc7cd7d0").docListItem()

        DocLink(title: "LT-011", destination: "doc:tarwin/decisions/lt/lt-011-tessera-system-events-whose-record-layout-libtessera-does-a61afec8").docListItem()

        DocLink(title: "LT-012", destination: "doc:tarwin/decisions/lt/lt-012-calls-the-specification-mentions-outside-the-135-call-a770a43b").docListItem()

        DocLink(title: "LT-013", destination: "doc:tarwin/decisions/lt/lt-013-thread-spawn-on-tarwin-is-composed-in-libtessera-b91403b3").docListItem()

        DocLink(title: "LT-014", destination: "doc:tarwin/decisions/lt/lt-014-a-thread-s-reservation-is-unmapped-by-another-5908ff11").docListItem()

        DocLink(title: "LT-015", destination: "doc:tarwin/decisions/lt/lt-015-the-control-block-s-shadow-stack-base-offset-2820023f").docListItem()

        DocLink(title: "LT-016", destination: "doc:tarwin/decisions/lt/lt-016-servicereply-refuses-before-entering-the-kernel-a-response-27f75484").docListItem()

        DocLink(title: "LT-017", destination: "doc:tarwin/decisions/lt/lt-017-libtesseranative-is-built-as-embedded-swift-with-70783019").docListItem()

        DocLink(title: "LT-018", destination: "doc:tarwin/decisions/lt/lt-018-the-31-target-probe-libtessera-tests-targetprobe-links-6862f574").docListItem()

        DocLink(title: "LT-019", destination: "doc:tarwin/decisions/lt/lt-019-submissionring-writes-a-record-and-never-enters-the-d672ec74").docListItem()

        DocLink(title: "LT-020", destination: "doc:tarwin/decisions/lt/lt-020-ring-operations-with-a-core-opcode-signal-wait-44f3f301").docListItem()

        DocLink(title: "LT-021", destination: "doc:tarwin/decisions/lt/lt-021-the-blocking-channel-call-is-the-overload-of-7ce70b41").docListItem()

        DocLink(title: "LT-022", destination: "doc:tarwin/decisions/lt/lt-022-memoryreserve-takes-its-alignment-as-a-required-argument-9ee8ca78").docListItem()

        DocLink(title: "LT-023", destination: "doc:tarwin/decisions/lt/lt-023-a-buffer-list-file-read-file-write-endpoint-ce32d27b").docListItem()

        DocLink(title: "LT-024", destination: "doc:tarwin/decisions/lt/lt-024-sendflags-transmittime-is-bit-2-of-the-send-b4f3af70").docListItem()

        DocLink(title: "LT-025", destination: "doc:tarwin/decisions/lt/lt-025-libtessera-s-hypervisor-domain-is-libtesseranative-e5d7752b").docListItem()

        DocLink(title: "LT-026", destination: "doc:tarwin/decisions/lt/lt-026-virtualcpurun-returns-a-virtualcpuexit-decoded-from-the-9d52b1d4").docListItem()

        DocLink(title: "LT-027", destination: "doc:tarwin/decisions/lt/lt-027-virtualmachinedirtylog-takes-the-whole-range-and-the-bf1d7eca").docListItem()

        DocLink(title: "LT-028", destination: "doc:tarwin/decisions/lt/lt-028-virtualcpucomplete-value-supplies-the-value-a-load-scalar-850d6e83").docListItem()

        DocLink(title: "LT-029", destination: "doc:tarwin/decisions/lt/lt-029-the-launcher-s-two-train-private-calls-ex-f5d8827f").docListItem()

        DocLink(title: "LT-030", destination: "doc:tarwin/decisions/lt/lt-030-the-fifteen-calls-of-the-train-private-device-c72c0dd2").docListItem()

        DocLink(title: "LT-031", destination: "doc:tarwin/decisions/lt/lt-031-the-generation-page-of-tw-042-is-the-00bba455").docListItem()

        DocLink(title: "LT-032", destination: "doc:tarwin/decisions/lt/lt-032-a-process-reads-the-counter-of-section-17-e2ac83c5").docListItem()

        DocLink(title: "LT-033", destination: "doc:tarwin/decisions/lt/lt-033-libtessera-has-typed-methods-for-the-device-end-0efb120d").docListItem()

        DocLink(title: "LT-034", destination: "doc:tarwin/decisions/lt/lt-034-libtessera-has-typed-methods-for-the-four-968224b6").docListItem()

        DocLink(title: "LT-035", destination: "doc:tarwin/decisions/lt/lt-035-probeattach-probe-image-hook-point-maps-65544-libtessera-fc9b7b14").docListItem()

        DocLink(title: "LT-036", destination: "doc:tarwin/decisions/lt/lt-036-submissionring-has-a-typed-method-for-each-endpoint-10cc6fea").docListItem()

        DocLink(title: "LT-037", destination: "doc:tarwin/decisions/lt/lt-037-a-thread-writes-user-trace-events-into-its-e9169a28").docListItem()

        DocLink(title: "LT-038", destination: "doc:tarwin/decisions/lt/lt-038-the-tests-that-run-libtessera-s-namespace-row-08baa7e3").docListItem()

        DocLink(title: "LT-039", destination: "doc:tarwin/decisions/lt/lt-039-libtessera-s-target-probe-libtessera-tests-targetprobe-2ecb3464").docListItem()

        DocLink(title: "LT-040", destination: "doc:tarwin/decisions/lt/lt-040-the-performance-session-tests-libtessera-tests-b3d99c7e").docListItem()

        DocLink(title: "LT-041", destination: "doc:tarwin/decisions/lt/lt-041-libtessera-has-typed-methods-for-the-time-service-46876fae").docListItem()

        DocLink(title: "LT-042", destination: "doc:tarwin/decisions/lt/lt-042-probeattach-follows-the-wire-the-kernel-s-provider-65ca6704").docListItem()

        DocLink(title: "LT-043", destination: "doc:tarwin/decisions/lt/lt-043-the-waiting-form-of-service-reply-ip-082-a77031c5").docListItem()

        DocLink(title: "LT-044", destination: "doc:tarwin/decisions/lt/lt-044-the-kernel-stack-form-of-thread-spawn-crash-48f31a1f").docListItem()

        DocLink(title: "LT-045", destination: "doc:tarwin/decisions/lt/lt-045-debug-isattached-and-debug-break-are-tested-on-7f7b9758").docListItem()

        DocLink(title: "LT-046", destination: "doc:tarwin/decisions/lt/lt-046-the-random-row-is-tested-on-the-kernel-d77e0af5").docListItem()

        DocLink(title: "LT-047", destination: "doc:tarwin/decisions/lt/lt-047-systeminfopage-is-the-shared-read-only-page-behind-6d2d5d37").docListItem()

        DocLink(title: "LT-048", destination: "doc:tarwin/decisions/lt/lt-048-power-read-page-never-falls-back-to-the-cb7732c6").docListItem()

        DocLink(title: "LT-049", destination: "doc:tarwin/decisions/lt/lt-049-time-read-clock-page-never-falls-back-to-bf22fc42").docListItem()

        DocLink(title: "LT-050", destination: "doc:tarwin/decisions/lt/lt-050-a-time-page-read-that-loses-the-publication-6f5e2408").docListItem()

        DocLink(title: "LT-051", destination: "doc:tarwin/decisions/lt/lt-051-deviceroot-node-and-event-records-are-decoded-in-2ad80c7a").docListItem()

        DocLink(title: "LT-052", destination: "doc:tarwin/decisions/lt/lt-052-the-target-probe-publishes-the-generation-page-immediately-9895329f").docListItem()

        DocLink(title: "LT-053", destination: "doc:tarwin/decisions/lt/lt-053-the-target-probe-s-kernel-half-services-the-3854beea").docListItem()

        DocLink(title: "LT-054", destination: "doc:tarwin/decisions/lt/lt-054-the-target-probe-publishes-the-system-information-page-49b3a56f").docListItem()

        DocLink(title: "LT-055", destination: "doc:tarwin/decisions/lt/lt-055-the-seventeen-train-private-power-service-calls-of-098ea65e").docListItem()

        DocLink(title: "LT-058", destination: "doc:tarwin/decisions/lt/lt-058-the-launch-resource-s-train-private-launch-next-732e13e1").docListItem()

        DocLink(title: "LT-059", destination: "doc:tarwin/decisions/lt/lt-059-the-positional-file-data-methods-are-exported-under-56ae0618").docListItem()

        DocLink(title: "LT-060", destination: "doc:tarwin/decisions/lt/lt-060-random-fill-is-exported-under-its-exact-contract-4b798a8b").docListItem()

        DocLink(title: "LT-061", destination: "doc:tarwin/decisions/lt/lt-061-the-stream-enumeration-record-is-deviceinfo-the-system-2865a908").docListItem()

        DocLink(title: "LT-062", destination: "doc:tarwin/decisions/lt/lt-062-grant-info-output-is-decoded-by-grantrecord-wire-d59e8840").docListItem()

        DocLink(title: "LT-063", destination: "doc:tarwin/decisions/lt/lt-063-the-entitlement-page-libtessera-md-section-11-6-64ca6c80").docListItem()

        DocLink(title: "LT-064", destination: "doc:tarwin/decisions/lt/lt-064-launchinfocreateurl-address-arguments-is-part-of-ad997bab").docListItem()

        DocLink(title: "LT-065", destination: "doc:tarwin/decisions/lt/lt-065-launchinfo-bytes-is-a-strict-borrowing-view-of-c6225c47").docListItem()

        DocLink(title: "LT-066", destination: "doc:tarwin/decisions/lt/lt-066-entitlementset-validates-every-entitlement-name-as-well-4e063c45").docListItem()

        DocLink(title: "LT-067", destination: "doc:tarwin/decisions/lt/lt-067-messagedecoder-getstring-is-the-borrowing-read-for-a-3c291bc5").docListItem()

        DocLink(title: "LT-068", destination: "doc:tarwin/decisions/lt/lt-068-the-process-facing-startup-helpers-are-borrowing-569bf264").docListItem()

        DocLink(title: "LT-069", destination: "doc:tarwin/decisions/lt/lt-069-w-x-is-never-pre-refused-in-libtesseranative-3f751836").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
