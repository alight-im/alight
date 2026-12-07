import DocKit

/// DocKit conversion of `FZ-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-021 — The virtio harness (virtio-guest) plays the device against VirtioGuest and judges every…", path: "tarwin/decisions/fz/fz-021-the-virtio-harness-virtio-guest-plays-the-device-8958073e")
enum DecisionFZ021TheVirtioHarnessVirtioGuestPlays8958073E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The virtio harness (`virtio-guest`) plays the device against `VirtioGuest` and judges every result with its own account of virtio 1.2: a ring model that knows which descriptors the device holds and how many bytes it may write, a register model per transport, and its own readers of the PCI capability list, the block, net and input configuration and the net header. Where the text gives a driver a choice the harness accepts either answer and never calls it a defect: a capability with a reserved BAR, an unaligned capability pointer, a structure too short to hold its fields, a list holding any structure outside its BAR, and a device that drops a status bit after acknowledging it may each be skipped or refused. Refusing a buffer when as many are outstanding as the ring has entries, and dropping a pending byte-stream result on `stop`, are taken as the package's contract. A lying device is scripted by the ordinal of the register read it answers falsely, so one input replays one conversation
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 22.2 and 25.2 put a device outside the trusted computing base. A check that compared the drivers with a second run of themselves would pass every shared mistake; a model that treats each permitted choice as mandatory would report conforming drivers as broken, and findings would stop being read
        """#)

        DocText("Evidence references").docHeading(1).tocID("evidence-references-1")

        DocMarkdown(#"""
        `conformance/fuzz/Sources/VirtioFuzz/`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2423, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
