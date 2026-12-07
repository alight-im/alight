import DocKit

/// DocKit conversion of `MM-160` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-160 — The synchronous cache-policy wire numbers are exact and exhaustive: 0 write-back, 1…", path: "tarwin/decisions/mm/mm-160-the-synchronous-cache-policy-wire-numbers-are-exact-4738764c")
enum DecisionMM160TheSynchronousCachePolicyWireNumbers4738764C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The synchronous cache-policy wire numbers are exact and exhaustive: 0 write-back, 1 write-combining, 2 uncached and 3 device. `Memory.info` reports the same values rather than folding device into uncached. Uncached and device are both accepted only for device-MMIO backing; MMIO may alternate between those two hardware memory domains but may never become write-back.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 names four distinct cache policies. Representing device as uncached made the policy operation and query unable to restore or report the initial MMIO attribute after a write-combining or uncached change, while a value-3 escape without the device-memory ownership check would have let ordinary RAM acquire device-memory semantics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1249, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
