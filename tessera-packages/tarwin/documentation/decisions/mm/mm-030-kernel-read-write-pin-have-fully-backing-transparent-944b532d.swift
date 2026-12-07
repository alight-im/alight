import DocKit

/// DocKit conversion of `MM-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-030 — Kernel read/write/pin have fully backing-transparent variants that restore compressed…", path: "tarwin/decisions/mm/mm-030-kernel-read-write-pin-have-fully-backing-transparent-944b532d")
enum DecisionMM030KernelReadWritePinHaveFully944B532D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel read/write/pin have fully backing-transparent variants that restore compressed and swapped pages through one `resolveBackingPages` path; demand-zero holes are never materialized by restoration.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 object operations must be transparent to backing state; without one composition integrators would open-code restoration and could read a swapped page as a zero hole or fail a DMA pin on invisible state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 621, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
