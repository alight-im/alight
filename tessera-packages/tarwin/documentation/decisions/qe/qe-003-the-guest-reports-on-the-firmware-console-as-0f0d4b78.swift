import DocKit

/// DocKit conversion of `QE-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-003 — The guest reports on the firmware console as lines TARWIN-E2E <name>[ <hex>]; the…", path: "tarwin/decisions/qe/qe-003-the-guest-reports-on-the-firmware-console-as-0f0d4b78")
enum DecisionQE003TheGuestReportsOnTheFirmware0F0D4B78 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest reports on the firmware console as lines `TARWIN-E2E <name>[ <hex>]`; the evaluator ignores everything else on the console and does not accept a line cut off before its terminator.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The firmware console is the one output available on all three architectures before the kernel runs, and firmware writes its own text to it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2309, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
