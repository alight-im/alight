import DocKit

/// DocKit conversion of `MM-213` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-213 — aarch64 invalidates a user range with the inner-shareable ASID-tagged instructions…", path: "tarwin/decisions/mm/mm-213-aarch64-invalidates-a-user-range-with-the-inner-d740c335")
enum DecisionMM213Aarch64InvalidatesAUserRangeWithD740C335 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 invalidates a user range with the inner-shareable ASID-tagged instructions (`ArmUserInvalidator`, `tarwin-mm/ports/Sources/TarwinMMPorts/UserInvalidationAarch64.swift`): the range forms where every CPU has them, one instruction per 16 KiB page otherwise, leaf-only unless table pages were unlinked. A range that needs more instructions than a live edit may issue, or that the architecture package refuses to plan, is invalidated as the whole ASID. If even that is refused the invalidator records that it is no longer intact and the address space must not run again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.1 names the instruction forms but not when a range stops being worth naming page by page. The inner-shareable instructions reach every CPU by themselves, so the port needs no per-CPU state. Widening to the ASID removes more than was asked and never less, at the cost of refills; the bound is the architecture package's own (`armLiveEditMaximumInvalidations`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2639, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
