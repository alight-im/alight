import DocKit

/// Context page for the DocKit conversion of the cross-cutting Tessera
/// implementation decision log.
///
/// Individual rows live in additive pages under the `tj` shard. The markdown
/// original remains canonical until the DocKit pipeline renders this tree
/// end-to-end; do not delete it yet.
@DocPage(title: "Tessera implementation decision log", path: "tarwin/decisions/tessera-log")
enum TesseraImplementationDecisionLog {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Tessera implementation decision log").docHeading(1).tocID("source-title")

        DocText(#"""
        This log uses the format of Tarwin Appendix B: what was chosen, and why the choice is the safe reading of a place the normative specification left open.
        """#)

        DocText("Conversion shape").docHeading(1).tocID("conversion-shape")

        DocText(#"""
        Each row of `docs/decisions.md` is converted to its own DocKit page in the `tj` shard. The pages preserve the decision and reason cells verbatim, including every evidence and test reference those cells carry; this context does not restate or compress their content.
        """#)

        DocText("Conversion integrity").docHeading(1).tocID("conversion-integrity")

        DocText(#"""
        The conversion-integrity page records the fidelity rules, digest scheme, repeatable render gate and verification evidence for this log together with the larger Tarwin ledger; it does not replace the nine row pages.
        """#)

        DocLink(title: "Decision ledger conversion integrity", destination: "doc:tarwin/decisions/conversion-integrity").docListItem()

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocText(#"""
        The nine links below are navigation to the additive row pages. Their labels are only the ledger identifiers; the full decision and reason text lives on the linked page and is not summarised here. The TJ shard page exposes the same row list through the shard-navigation shape used by the larger Tarwin ledger.
        """#)

        DocLink(title: "TJ shard navigation", destination: "doc:tarwin/decisions/shards/tj").docListItem()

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
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator, so a later source edit is distinguishable from the row that was converted.
        """#)
    }
}
