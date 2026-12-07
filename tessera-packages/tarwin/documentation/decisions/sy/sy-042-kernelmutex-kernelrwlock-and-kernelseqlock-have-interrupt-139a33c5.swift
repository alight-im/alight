import DocKit

/// DocKit conversion of `SY-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-042 — KernelMutex, KernelRwLock and KernelSeqLock have interrupt-safe forms of every gate-protected operation.", path: "tarwin/decisions/sy/sy-042-kernelmutex-kernelrwlock-and-kernelseqlock-have-interrupt-139a33c5")
enum DecisionSY042KernelmutexKernelrwlockAndKernelseqlockHaveInterrupt139A33C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelMutex`, `KernelRwLock` and `KernelSeqLock` have interrupt-safe forms of every gate-protected operation. Sleeping-lock admission, cancellation, release, inheritance snapshots, owner snapshots and owner visitation mask immediately before the state gate and restore the exact caller token only after it is released, with donation, wake and owner evidence publications inside the masked section. Mutex adaptive spinning stays outside the mask because it holds no gate; `currentOwner` and sequence-lock readers need no mask because they never take one. Sequence-lock writers use a begin/end ticket or the scoped form, with both odd/even publications inside the masked writer-gate section.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A sleeping lock cannot itself be acquired in interrupt context, but its timeout, cancellation, wake evidence and ownership publication can be driven by timer or device interrupts on the same CPU as an interrupted thread-context operation. Before these forms there was no correct caller-side discipline for that sharing: masking only the spin lock acquisition still left the complete mutation/publication edge outside the architecture mask, while forgetting the mask deadlocked the interrupt on the gate its victim held. Sequence-lock writers have the same same-CPU gate shape even though readers remain lock-free. Tests: `LockInterruptTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 203, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
