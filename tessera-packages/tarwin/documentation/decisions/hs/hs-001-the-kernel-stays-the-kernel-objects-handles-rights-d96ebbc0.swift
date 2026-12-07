import DocKit

/// DocKit conversion of `HS-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-001 — The kernel stays the kernel: objects, handles, rights, IPC, scheduling policy, the…", path: "tarwin/decisions/hs/hs-001-the-kernel-stays-the-kernel-objects-handles-rights-d96ebbc0")
enum DecisionHS001TheKernelStaysTheKernelObjectsD96EBBC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel stays the kernel: objects, handles, rights, IPC, scheduling policy, the loader, code-signing checks, TRFS and the network stack run in `tarwind`, from the same Tarwin packages. Only layer 0 (section 36.1) is replaced, by `tarwin-arch-hosted`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 549, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
