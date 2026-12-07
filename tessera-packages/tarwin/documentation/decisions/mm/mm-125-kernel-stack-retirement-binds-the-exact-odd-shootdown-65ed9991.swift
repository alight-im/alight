import DocKit

/// DocKit conversion of `MM-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-125 — Kernel-stack retirement binds the exact odd shootdown ticket started for that unmap…", path: "tarwin/decisions/mm/mm-125-kernel-stack-retirement-binds-the-exact-odd-shootdown-65ed9991")
enum DecisionMM125KernelStackRetirementBindsTheExact65ED9991 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-stack retirement binds the exact odd shootdown ticket started for that unmap before accepting completion evidence. A retry may advance only to a later ticket; completion of the bound or a later serialized ticket releases the slot, while unbound, pending, failed or older evidence never does.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.3 stack backing cannot be reused while any CPU retains its translation, but a bare `.complete` token does not identify which invalidation it proves. Because MM-112 serializes tickets, a later completion implies earlier completion; older or unrelated evidence does not.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1056, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
