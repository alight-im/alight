import DocKit

/// Navigation for the `HK` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "HK decision shard", path: "tarwin/decisions/shards/hk")
enum DecisionShardHK {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("HK decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 24 Tarwin implementation decision pages whose identifier prefix is HK.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "HK-001", destination: "doc:tarwin/decisions/hk/hk-001-the-hosted-kernel-resolves-a-32-bit-wait-46480bec").docListItem()

        DocLink(title: "HK-002", destination: "doc:tarwin/decisions/hk/hk-002-hosted-memory-pressure-uses-the-dispatch-delivered-host-fa387a39").docListItem()

        DocLink(title: "HK-003", destination: "doc:tarwin/decisions/hk/hk-003-hosted-footprint-limit-enforcement-happens-when-exact-f9833dd6").docListItem()

        DocLink(title: "HK-004", destination: "doc:tarwin/decisions/hk/hk-004-hosted-memory-object-footprint-uses-live-backing-families-cb0df61c").docListItem()

        DocLink(title: "HK-005", destination: "doc:tarwin/decisions/hk/hk-005-hosted-ipc-footprint-charges-each-channel-direction-s-75a20717").docListItem()

        DocLink(title: "HK-006", destination: "doc:tarwin/decisions/hk/hk-006-hosted-fixed-metadata-footprint-charges-each-live-process-6ad6aa9b").docListItem()

        DocLink(title: "HK-007", destination: "doc:tarwin/decisions/hk/hk-007-hosted-process-metadata-footprint-charges-the-fixed-per-471e6efb").docListItem()

        DocLink(title: "HK-008", destination: "doc:tarwin/decisions/hk/hk-008-hosted-thread-execution-metadata-charges-each-live-c2fa066d").docListItem()

        DocLink(title: "HK-009", destination: "doc:tarwin/decisions/hk/hk-009-hosted-channel-pair-metadata-charges-one-channelpair-35e66fc7").docListItem()

        DocLink(title: "HK-010", destination: "doc:tarwin/decisions/hk/hk-010-hosted-port-metadata-charges-the-fixed-portobject-852a2180").docListItem()

        DocLink(title: "HK-011", destination: "doc:tarwin/decisions/hk/hk-011-hosted-event-metadata-charges-one-eventendpoints-04dd692e").docListItem()

        DocLink(title: "HK-012", destination: "doc:tarwin/decisions/hk/hk-012-hosted-timer-metadata-charges-one-occupied-fixed-timerslot-a0786fb2").docListItem()

        DocLink(title: "HK-013", destination: "doc:tarwin/decisions/hk/hk-013-hosted-async-observer-metadata-charges-the-fixed-storage-1ab845f1").docListItem()

        DocLink(title: "HK-014", destination: "doc:tarwin/decisions/hk/hk-014-hosted-process-metadata-also-charges-the-occupied-26852b5e").docListItem()

        DocLink(title: "HK-015", destination: "doc:tarwin/decisions/hk/hk-015-hosted-wait-propagation-metadata-charges-one-occupied-a463d6bc").docListItem()

        DocLink(title: "HK-016", destination: "doc:tarwin/decisions/hk/hk-016-hosted-operation-timeout-metadata-charges-one-occupied-e8787c3a").docListItem()

        DocLink(title: "HK-017", destination: "doc:tarwin/decisions/hk/hk-017-hosted-wait-sleeper-metadata-charges-one-occupied-1fe5e27b").docListItem()

        DocLink(title: "HK-018", destination: "doc:tarwin/decisions/hk/hk-018-hosted-job-objects-reconcile-their-registration-lifetime-fca37249").docListItem()

        DocLink(title: "HK-019", destination: "doc:tarwin/decisions/hk/hk-019-hosted-job-node-metadata-charges-one-occupied-jobnode-86a8b2fa").docListItem()

        DocLink(title: "HK-020", destination: "doc:tarwin/decisions/hk/hk-020-hosted-memory-object-kernel-metadata-charges-one-occupied-56b66ad7").docListItem()

        DocLink(title: "HK-021", destination: "doc:tarwin/decisions/hk/hk-021-fixed-kernel-memory-audit-closure-after-hk-006-b4c995fc").docListItem()

        DocLink(title: "HK-022", destination: "doc:tarwin/decisions/hk/hk-022-hosted-scheduler-slot-metadata-charges-one-occupied-413ea3fd").docListItem()

        DocLink(title: "HK-023", destination: "doc:tarwin/decisions/hk/hk-023-hosted-endpoint-worker-records-charge-each-live-endpoint-697f46cd").docListItem()

        DocLink(title: "HK-024", destination: "doc:tarwin/decisions/hk/hk-024-hosted-network-protocol-memory-beyond-the-endpoint-binding-a67c0a8e").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
