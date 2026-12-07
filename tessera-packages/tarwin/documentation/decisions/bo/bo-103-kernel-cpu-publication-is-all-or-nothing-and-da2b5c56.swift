import DocKit

/// DocKit conversion of `BO-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-103 — Kernel CPU publication is all-or-nothing and in immutable firmware inventory order.", path: "tarwin/decisions/bo/bo-103-kernel-cpu-publication-is-all-or-nothing-and-da2b5c56")
enum DecisionBO103KernelCpuPublicationIsAllOrDA2B5C56 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel CPU publication is all-or-nothing and in immutable firmware inventory order. The boot processor is published as the boot CPU only because architectural entry code enables its mandatory security features before the first kernel call; every secondary is published only after its exact startup, security-ready and kernel-entry transitions. Publication output is validated before any write, must be disjoint from the inventory and startup-state scratch, and an unentered secondary refuses the whole population with the inventory index and hardware identity as evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires mandatory security features before ordinary kernel code runs on a CPU but does not state how a partially started population is represented. Publishing only after the exact transitions keeps the kernel from scheduling onto unadmitted processors; immutable inventory order makes evidence stable; disjoint validated output prevents startup scratch from being mistaken for publication. All-or-nothing is fail-closed because a subset would silently change machine topology after admission. Tests: `CPUPublicationTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3098, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
