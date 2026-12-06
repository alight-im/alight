import DocKit

/// Navigation for the `TJ` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "TJ decision shard", path: "tarwin/decisions/shards/tj")
enum DecisionShardTJ {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("TJ decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 9 Tessera implementation decision log pages whose identifier prefix is TJ.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "TJ-001", destination: "doc:tarwin/decisions/tj/tj-001-trfs-journal-rejects-a-volume-geometry-smaller-than-18dceb6d").docListItem()

        DocLink(title: "TJ-002", destination: "doc:tarwin/decisions/tj/tj-002-a-trfs-journal-mount-incarnation-token-is-a-f975609c").docListItem()

        DocLink(title: "TJ-003", destination: "doc:tarwin/decisions/tj/tj-003-a-failed-appended-sector-write-abandons-the-whole-817df6d0").docListItem()

        DocLink(title: "TJ-004", destination: "doc:tarwin/decisions/tj/tj-004-swiftq-executes-jobs-by-fork-exec-of-the-3c457f56").docListItem()

        DocLink(title: "TJ-005", destination: "doc:tarwin/decisions/tj/tj-005-swiftqd-is-a-single-threaded-poll-event-loop-48b7e136").docListItem()

        DocLink(title: "TJ-006", destination: "doc:tarwin/decisions/tj/tj-006-when-swiftqd-dies-queued-state-is-cleanly-lost-ac1d0762").docListItem()

        DocLink(title: "TJ-007", destination: "doc:tarwin/decisions/tj/tj-007-the-swiftq-socket-lives-in-the-user-runtime-e8eaf746").docListItem()

        DocLink(title: "TJ-008", destination: "doc:tarwin/decisions/tj/tj-008-a-trfs-journal-mutation-epoch-is-the-mount-81d54c99").docListItem()

        DocLink(title: "TJ-009", destination: "doc:tarwin/decisions/tj/tj-009-capacity-is-diagnosed-at-sector-or-extent-allocation-aa5c9600").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
