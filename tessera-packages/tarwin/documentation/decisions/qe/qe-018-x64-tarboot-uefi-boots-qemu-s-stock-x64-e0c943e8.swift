import DocKit

/// DocKit conversion of `QE-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-018 — x64 tarboot-uefi boots QEMU's stock x64 EDK II image (edk2-x86_64-code.fd); only…", path: "tarwin/decisions/qe/qe-018-x64-tarboot-uefi-boots-qemu-s-stock-x64-e0c943e8")
enum DecisionQE018X64TarbootUefiBootsQemuSE0C943E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 `tarboot-uefi` boots QEMU's stock x64 EDK II image (`edk2-x86_64-code.fd`); only `secure-uefi` uses `edk2-x86_64-secure-code.fd`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The control and the Secure Boot chain were the same firmware with different variable stores, so the control did not measure the stock firmware path its name and documentation describe. The distinction is currently invisible in the boundary because tarboot refuses every emulated x64 CPU before platform admission, but using the correct image keeps later firmware behavior from being hidden by the shortcut.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2323, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
