import DocKit

/// DocKit conversion of `QE-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-004 — The signed kernel entry is taken from tarboot's own kernel-entering diagnostic image…", path: "tarwin/decisions/qe/qe-004-the-signed-kernel-entry-is-taken-from-tarboot-ce89dc44")
enum DecisionQE004TheSignedKernelEntryIsTakenCE89DC44 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The signed kernel entry is taken from tarboot's own kernel-entering diagnostic image and its runner; the harness assembles the signed boot set, supplies it, and credits `kernel-core` only when that runner confirms the kernel's self-test. A failed attempt credits no stage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        That image is the only composition in the tree that authenticates a boot set in the guest and enters the kernel; it reports one result for the whole path, so partial credit would be a guess.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2310, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
