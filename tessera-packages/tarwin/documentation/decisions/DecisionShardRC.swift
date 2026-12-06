import DocKit

/// Navigation for the `RC` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "RC decision shard", path: "tarwin/decisions/shards/rc")
enum DecisionShardRC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("RC decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 28 Tarwin implementation decision pages whose identifier prefix is RC.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "RC-027", destination: "doc:tarwin/decisions/rc/rc-027-victim-shard-evacuation-is-pool-wide-maintenance-owned-13e87342").docListItem()

        DocLink(title: "RC-026", destination: "doc:tarwin/decisions/rc/rc-026-the-reclamation-aging-clock-counts-elapsed-pressure-thread-bea230c1").docListItem()

        DocLink(title: "RC-001", destination: "doc:tarwin/decisions/rc/rc-001-the-reclamation-ladder-of-section-13-10-rule-83a36918").docListItem()

        DocLink(title: "RC-002", destination: "doc:tarwin/decisions/rc/rc-002-free-memory-watermarks-scale-with-the-machine-critical-e8e1f9fd").docListItem()

        DocLink(title: "RC-003", destination: "doc:tarwin/decisions/rc/rc-003-aging-epochs-run-in-units-of-pressure-thread-acd6b3ee").docListItem()

        DocLink(title: "RC-004", destination: "doc:tarwin/decisions/rc/rc-004-coldness-thresholds-a-page-or-block-is-cold-40ef48a6").docListItem()

        DocLink(title: "RC-005", destination: "doc:tarwin/decisions/rc/rc-005-the-compressed-pool-is-a-fixed-set-of-25b4d7ef").docListItem()

        DocLink(title: "RC-006", destination: "doc:tarwin/decisions/rc/rc-006-a-new-compressed-page-stores-into-the-active-5e4ecd89").docListItem()

        DocLink(title: "RC-007", destination: "doc:tarwin/decisions/rc/rc-007-the-compaction-victim-is-the-non-empty-segment-d569b34c").docListItem()

        DocLink(title: "RC-008", destination: "doc:tarwin/decisions/rc/rc-008-swap-backing-is-fixed-stride-one-slot-is-58ba457b").docListItem()

        DocLink(title: "RC-009", destination: "doc:tarwin/decisions/rc/rc-009-the-swap-file-is-sized-at-boot-slots-1a9c7087").docListItem()

        DocLink(title: "RC-010", destination: "doc:tarwin/decisions/rc/rc-010-one-write-out-batch-is-the-smaller-of-b6aa0674").docListItem()

        DocLink(title: "RC-011", destination: "doc:tarwin/decisions/rc/rc-011-the-background-compactor-s-budget-is-32-block-c939c0a4").docListItem()

        DocLink(title: "RC-012", destination: "doc:tarwin/decisions/rc/rc-012-a-reclamation-pass-is-planned-before-it-is-746f420c").docListItem()

        DocLink(title: "RC-013", destination: "doc:tarwin/decisions/rc/rc-013-escalation-to-jetsam-requires-both-that-free-memory-5be405a6").docListItem()

        DocLink(title: "RC-014", destination: "doc:tarwin/decisions/rc/rc-014-a-reclamation-plan-is-executed-only-in-the-7bf1c8fe").docListItem()

        DocLink(title: "RC-015", destination: "doc:tarwin/decisions/rc/rc-015-the-purgeable-sweep-covers-the-whole-assigned-volatile-ddb6072a").docListItem()

        DocLink(title: "RC-016", destination: "doc:tarwin/decisions/rc/rc-016-inside-one-compression-batch-colder-pages-compress-before-7c2fe0d0").docListItem()

        DocLink(title: "RC-014", destination: "doc:tarwin/decisions/rc/rc-014-clean-file-cache-eviction-is-indexed-at-lease-54bdf03e").docListItem()

        DocLink(title: "RC-017", destination: "doc:tarwin/decisions/rc/rc-017-a-compactor-recompression-pass-executes-at-most-32-10e03355").docListItem()

        DocLink(title: "RC-018", destination: "doc:tarwin/decisions/rc/rc-018-swap-transfer-is-transactional-at-the-compressed-block-4382cc77").docListItem()

        DocLink(title: "RC-019", destination: "doc:tarwin/decisions/rc/rc-019-cross-shard-compressed-pool-compaction-moves-immutable-2cf7e5bf").docListItem()

        DocLink(title: "RC-020", destination: "doc:tarwin/decisions/rc/rc-020-a-victim-emptying-compressed-pool-pass-02d18f91").docListItem()

        DocLink(title: "RC-021", destination: "doc:tarwin/decisions/rc/rc-021-swap-write-out-execution-is-a-bounded-coldest-6c4c7774").docListItem()

        DocLink(title: "RC-022", destination: "doc:tarwin/decisions/rc/rc-022-the-normal-kernel-write-out-loop-is-owner-2fc012e0").docListItem()

        DocLink(title: "RC-023", destination: "doc:tarwin/decisions/rc/rc-023-a-reclamation-plan-no-longer-pre-divides-its-9d01dc3b").docListItem()

        DocLink(title: "RC-024", destination: "doc:tarwin/decisions/rc/rc-024-resident-compression-execution-is-one-bounded-batch-7ce92d7e").docListItem()

        DocLink(title: "RC-025", destination: "doc:tarwin/decisions/rc/rc-025-one-aging-epoch-is-atomic-from-the-pressure-cd69d7b2").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
