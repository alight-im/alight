import DocKit

/// DocKit conversion of `FZ-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-005 — The system-call entry oracle treats a call number outside the assigned table, an…", path: "tarwin/decisions/fz/fz-005-the-system-call-entry-oracle-treats-a-call-b7ef8021")
enum DecisionFZ005TheSystemCallEntryOracleTreatsB7EF8021 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The system-call entry oracle treats a call number outside the assigned table, an argument block outside the user range, misaligned, or unreadable, and an arity beyond the entry's scratch as refusals that must return a nonzero status without running any handler and without touching non-result registers; it does not fix which status code each returns.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §10.2 and §10.3 fix that the handler does not run and that the caller sees an error; the codes belong to LibTessera's per-train error table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2304, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
