import DocKit

/// DocKit conversion of `MM-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-008 — Pressure notices are generated in strict reverse band order (cached through foreground)…", path: "tarwin/decisions/mm/mm-008-pressure-notices-are-generated-in-strict-reverse-band-4b60989c")
enum DecisionMM008PressureNoticesAreGeneratedInStrict4B60989C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Pressure notices are generated in strict reverse band order (cached through foreground) with the Warning or Critical level carried by the notice; system-critical processes receive none. Jetsam evidence is a fixed caller-owned serial ledger that fails closed when full.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.10 requires lowest-band-first signalling and recorded jetsam events but no delivery or storage representation. Reverse band order is the literal priority order, and bounded caller-owned evidence follows the kernel's no-implicit-allocation rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 599, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
