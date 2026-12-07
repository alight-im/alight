import DocKit

/// DocKit conversion of `FZ-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-024 — The tvmm harness (tvmm-block) plays the guest of one virtio-blk function behind…", path: "tarwin/decisions/fz/fz-024-the-tvmm-harness-tvmm-block-plays-the-guest-3f7632b7")
enum DecisionFZ024TheTvmmHarnessTvmmBlockPlays3F7632B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The tvmm harness (`tvmm-block`) plays the guest of one virtio-blk function behind `VirtioPCIBridge` and implements `BlockHost` itself, so every guest-memory access, image call, pin, interrupt and reset the device model makes is judged by a model written from Virtio 1.3 (4.1.4 PCI transport, 2.7 split queues, 5.2.6 block requests), not from the device's own tables. Where 5.2.6 gives a request shape no meaning (data on a flush, a read with readable data, more ranges than the device's limit) the reference accepts either serving the stated operation or refusing it. After a hot removal the harness installs a new `VirtioBlock`: reinstalling a removed function is not something 24.3 asks of a VMM.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        24.2 and 24.3 give tvmm the device models and section 5.1 puts every guest outside the VMM's trust; a reference that copied the device's decoding would agree with its defects, and a property the standard does not state would report a choice as a defect.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2426, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
