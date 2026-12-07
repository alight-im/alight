import DocKit

/// DocKit conversion of `PD-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-015 — A device-tree register block is published as memory only when every ancestor bus has…", path: "tarwin/decisions/pd/pd-015-a-device-tree-register-block-is-published-as-0051b54a")
enum DecisionPD015ADeviceTreeRegisterBlockIs0051B54A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A device-tree register block is published as memory only when every ancestor bus has `ranges` and the block lies inside one entry; device-tree interrupts are published as raw specifier cells with the controller's phandle; a disabled node hides its subtree; a malformed blob is refused whole.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        An address on a bus without `ranges` (I2C, SPI) is not a CPU address, and guessing an identity mapping could grant a driver the wrong memory. Interrupt cells are binding-specific and belong to the interrupt controller's owner to decode.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2331, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
