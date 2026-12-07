import DocKit

/// DocKit conversion of `SE-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-011 — Treat kernel address randomization as a required hardening outcome and enumerate its…", path: "tarwin/decisions/se/se-011-treat-kernel-address-randomization-as-a-required-hardening-7c46543a")
enum DecisionSE011TreatKernelAddressRandomizationAsA7C46543A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Treat kernel address randomization as a required hardening outcome and enumerate its independent surfaces separately: kernel virtual base, kernel physical placement, direct map, allocator regions and per-CPU areas. Every surface must be present before the outcome bit may be reported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.6 requires separate randomization draws for these surfaces, while §25.2 makes address randomization part of kernel hardening without saying how the portable outcome is proven. Enumerating the surfaces prevents one randomized base from being misreported as the complete section 7.6 layout.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 509, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
