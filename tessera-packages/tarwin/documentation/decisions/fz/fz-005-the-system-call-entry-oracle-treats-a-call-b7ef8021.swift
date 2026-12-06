import DocKit

/// DocKit conversion of `FZ-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "FZ-005 — The system-call entry oracle treats a call number outside the assigned table, an…", path: "tarwin/decisions/fz/fz-005-the-system-call-entry-oracle-treats-a-call-b7ef8021")
enum DecisionFZ005TheSystemCallEntryOracleTreatsB7EF8021 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        The system-call entry oracle treats a call number outside the assigned table, an argument block outside the user range, misaligned, or unreadable, and an arity beyond the entry's scratch as refusals that must return a nonzero status without running any handler and without touching non-result registers; it does not fix which status code each returns.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        §10.2 and §10.3 fix that the handler does not run and that the caller sees an error; the codes belong to LibTessera's per-train error table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2304, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
