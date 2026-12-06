import DocKit

/// DocKit conversion of `PN-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "PN-026 — The chipset watchdog reports, once per boot, whether the previous boot ended in a…", path: "tarwin/decisions/pn/pn-026-the-chipset-watchdog-reports-once-per-boot-whether-47461d15")
enum DecisionPN026TheChipsetWatchdogReportsOncePer47461D15 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        The chipset watchdog reports, once per boot, whether the previous boot ended in a watchdog reset, and clears the hardware's indication.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        A watchdog reset leaves no panic record (§28.4); this is the only evidence that the last boot stopped scheduling, and belongs in the diagnostics recovery exports.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2790, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
