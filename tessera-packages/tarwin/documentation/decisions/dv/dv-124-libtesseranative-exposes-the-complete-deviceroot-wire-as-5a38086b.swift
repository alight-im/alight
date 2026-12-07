import DocKit

/// DocKit conversion of `DV-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-124 — LibTesseraNative exposes the complete DeviceRoot wire as deviceRootCreateSlot…", path: "tarwin/decisions/dv/dv-124-libtesseranative-exposes-the-complete-deviceroot-wire-as-5a38086b")
enum DecisionDV124LibtesseranativeExposesTheCompleteDevicerootWire5A38086B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTesseraNative exposes the complete DeviceRoot wire as `deviceRootCreateSlot`, `deviceRootChange`, `deviceRootSnapshotNode` and `deviceRootChangeEvent`. The record calls allocate one fixed 64- or 66-word buffer, let the kernel write it, and decode it into `DeviceRootNode` or `DeviceRootEvent`; a nil `after` means the snapshot sentinel. Aperture arrays use the record count bounded by sixteen, group zero decodes as no assigned group, and malformed record kind or version is `BadState`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DV-123 fixes the kernel wire but section 10.1 permits system calls only through LibTessera. Keeping decoding in LibTessera rather than DeviceKit preserves the layer boundary: DeviceKit receives typed hardware inventory and does not learn syscall register packing. `deviceRootCallsCarryTheirWordsAndDecodeTheirRecords` runs the calls through the kernel provider for every instruction-set encoding, including exact wire order, event decoding and pre-kernel rejection of a negative index. `libtessera-bench` measures the fixed-record worst case in release: the summary costs 23.95 ns and decoding a full sixteen-aperture snapshot or event record costs 155.03/147.43 ns on the hosted test machine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2720, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
