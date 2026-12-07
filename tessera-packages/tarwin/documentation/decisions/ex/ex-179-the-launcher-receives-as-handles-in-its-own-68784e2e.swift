import DocKit

/// DocKit conversion of `EX-179` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-179 — The Launcher receives, as handles in its own table, a capability to the executable…", path: "tarwin/decisions/ex/ex-179-the-launcher-receives-as-handles-in-its-own-68784e2e")
enum DecisionEX179TheLauncherReceivesAsHandlesIn68784E2E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Launcher receives, as handles in its own table, a capability to the executable (startup tag 14), to the job the parent named (13, only when it named one) and to the arguments Memory (8, only when named), each with exactly the rights of the parent's handle, followed by the parent's startup entries in their order. The parent keeps its handles to the executable, job and arguments; its startup entries leave its table (LibTessera 11.2 "consumed on submission") all together or not at all (`HandleTable.moveForLaunch`). An entry with a nonzero rights mask is narrowed in the kernel to the mask plus `Transfer`, and the mask is reported beside the handle so the Launcher removes `Transfer` when the mask lacks it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        No right is amplified on the way: the Launcher can give the child nothing the parent did not hold. `Transfer` must survive the hop or the Launcher could not pass the handle on.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 969, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
