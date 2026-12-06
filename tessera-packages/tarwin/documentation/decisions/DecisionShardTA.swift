import DocKit

/// Navigation for the `TA` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "TA decision shard", path: "tarwin/decisions/shards/ta")
enum DecisionShardTA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("TA decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 24 Tarwin implementation decision pages whose identifier prefix is TA.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "TA-028", destination: "doc:tarwin/decisions/ta/ta-028-hostprocess-is-the-exclusive-hosted-child-process-launch-18865760").docListItem()

        DocLink(title: "TA-026", destination: "doc:tarwin/decisions/ta/ta-026-retired-process-generations-carry-an-exact-pending-memory-8c9211ea").docListItem()

        DocLink(title: "TA-027", destination: "doc:tarwin/decisions/ta/ta-027-the-hosted-task-host-validates-guest-execution-addresses-8621a4d1").docListItem()

        DocLink(title: "TA-025", destination: "doc:tarwin/decisions/ta/ta-025-a-lifecycle-record-whose-32-bit-generation-is-697bc4c4").docListItem()

        DocLink(title: "TA-024", destination: "doc:tarwin/decisions/ta/ta-024-a-lifecycle-worker-round-reports-remaining-work-as-db28b410").docListItem()

        DocLink(title: "TA-023", destination: "doc:tarwin/decisions/ta/ta-023-lifecycle-check-embedded-sh-compiles-tarwintasklifecycle-47d5fc1f").docListItem()

        DocLink(title: "TA-020", destination: "doc:tarwin/decisions/ta/ta-020-lifecycle-terminal-standing-job-kill-attribution-runs-5677d4a4").docListItem()

        DocLink(title: "TA-021", destination: "doc:tarwin/decisions/ta/ta-021-deferred-lifecycle-worker-access-to-a-task-space-eabaf0f6").docListItem()

        DocLink(title: "TA-019", destination: "doc:tarwin/decisions/ta/ta-019-lifecycle-jetsam-lookup-and-the-task-space-termination-5fd72673").docListItem()

        DocLink(title: "TA-018", destination: "doc:tarwin/decisions/ta/ta-018-the-hosted-task-gate-and-tls-veneers-save-1834d867").docListItem()

        DocLink(title: "TA-015", destination: "doc:tarwin/decisions/ta/ta-015-lifecycle-footprint-mutation-exists-only-as-term-wise-1695bb43").docListItem()

        DocLink(title: "TA-014", destination: "doc:tarwin/decisions/ta/ta-014-lifecycle-standing-kicks-and-footprint-violation-work-use-d9f45761").docListItem()

        DocLink(title: "TA-013", destination: "doc:tarwin/decisions/ta/ta-013-a-refused-lifecycle-memory-release-edge-joins-a-e174f3e7").docListItem()

        DocLink(title: "TA-012", destination: "doc:tarwin/decisions/ta/ta-012-lifecycle-memory-release-is-exact-pending-work-whenever-518b8ccf").docListItem()

        DocLink(title: "TA-011", destination: "doc:tarwin/decisions/ta/ta-011-lifecycle-footprint-accounting-carries-the-exact-per-image-02677eb7").docListItem()

        DocLink(title: "TA-010", destination: "doc:tarwin/decisions/ta/ta-010-the-task-space-registration-occupied-by-every-created-8a229c70").docListItem()

        DocLink(title: "TA-009", destination: "doc:tarwin/decisions/ta/ta-009-the-memory-pressure-registration-a-lifecycle-admission-c68cfbd4").docListItem()

        DocLink(title: "TA-008", destination: "doc:tarwin/decisions/ta/ta-008-one-occupied-lifecycle-process-registration-charges-its-2c0da826").docListItem()

        DocLink(title: "TA-007", destination: "doc:tarwin/decisions/ta/ta-007-lifecycle-admission-charges-a-newly-created-process-s-e9f60ac9").docListItem()

        DocLink(title: "TA-006", destination: "doc:tarwin/decisions/ta/ta-006-processterminationcontract-names-all-six-11-5-death-db262b94").docListItem()

        DocLink(title: "TA-004", destination: "doc:tarwin/decisions/ta/ta-004-lifecycle-termination-is-itself-a-fixed-exactly-once-df73484e").docListItem()

        DocLink(title: "TA-005", destination: "doc:tarwin/decisions/ta/ta-005-a-terminal-job-standing-is-both-policy-and-d7e0af76").docListItem()

        DocLink(title: "TA-016", destination: "doc:tarwin/decisions/ta/ta-016-lifecycle-admission-s-fixed-memory-charge-includes-one-54f7a13d").docListItem()

        DocLink(title: "TA-017", destination: "doc:tarwin/decisions/ta/ta-017-lifecycle-scheduler-i-o-projection-carries-the-process-11c4525d").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
