import DocKit

/// DocKit conversion of `QE-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-007 — A kernel package counts as not compiling in the kernel profile only when its compile…", path: "tarwin/decisions/qe/qe-007-a-kernel-package-counts-as-not-compiling-in-94d3d6ca")
enum DecisionQE007AKernelPackageCountsAsNot94D3D6CA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A kernel package counts as not compiling in the kernel profile only when its compile ended with a compiler diagnostic. A compile that ended in a compiler crash, without a diagnostic or on an unreadable source file is the compiler failing: the harness forgets the composition's remembered failure, composes once more, and stops without a verdict (exit 2, nothing recorded) if the compiler still fails.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        On 2026-12-03 a workspace mount dropped under a running compile; the compiler died of a bus error on `TarwinMM`, the composition remembered it as a profile failure and the boots of that image were recorded as partial for a package that compiles. A recorded boundary must be the tree's, not the machine's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2313, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
