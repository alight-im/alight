import DocKit

/// DocKit conversion of `MM-198` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-198 — No function of tarwin-mm recurses.", path: "tarwin/decisions/mm/mm-198-no-function-of-tarwin-mm-recurses-every-ordered-94a1b180")
enum DecisionMM198NoFunctionOfTarwinMmRecurses94A1B180 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        No function of `tarwin-mm` recurses. Every ordered index of the package (address-space mappings and reservations, an object's contiguous runs, kernel stacks, large-page translations, pressure victims, kernel regions, heap zones) is an AVL tree over caller-owned records with child links and no parent link; insertion, removal, removal of a minimum and the in-order walks keep the way down in a `TreePath`, a fixed 96-word record in the operation's own frame, and relink and rebalance in a loop as they pop it. 96 is above the 90 levels an AVL tree whose record count fits an `Int` can reach (`kcore` `IntrusiveTree.maximumHeight`); a path that would not fit is a corrupted tree and stops the kernel.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 rule 5 allows recursion only with a stated bound and section 8.3 needs a stack depth for every kernel entry; the stack analysis refused the linked aarch64 kernel on `KernelAddressLayout.insertNode` (`TARWIN-K0002`), and 26 more functions of the package recursed the same way. Stating a bound of 90 on each would have charged 90 frames of every one of them to the depth; the path costs 768 bytes once per operation whatever the tree holds. Parent links were not added because the records are sized into caller-provided storage across the package.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1707, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
