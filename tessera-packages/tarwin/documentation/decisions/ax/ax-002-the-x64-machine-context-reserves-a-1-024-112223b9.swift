import DocKit

/// DocKit conversion of `AX-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-002 — The x64 machine context reserves a 1,024-byte XSAVE area and eagerly saves/restores…", path: "tarwin/decisions/ax/ax-002-the-x64-machine-context-reserves-a-1-024-112223b9")
enum DecisionAX002TheX64MachineContextReservesA112223B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 machine context reserves a 1,024-byte XSAVE area and eagerly saves/restores XSAVE features 0 through 2 using the standard (non-compacted) 64-bit XSAVE format. Other architectural extended state is outside the baseline context until the machine owner extends the XSAVE mask and area.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8 requires eager ordinary vector state but does not choose an XSAVE area representation. A fixed caller-pinned area is the architectural save format; the x64.v3 baseline covers x87, SSE and AVX while keeping unsupported-state corruption impossible.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1310, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
