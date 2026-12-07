import DocKit

/// DocKit conversion of `IM-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-029 — Device registers the bootstrap needs (the interrupt controller on aarch64) are mapped…", path: "tarwin/decisions/im/im-029-device-registers-the-bootstrap-needs-the-interrupt-bff87f00")
enum DecisionIM029DeviceRegistersTheBootstrapNeedsTheBFF87F00 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device registers the bootstrap needs (the interrupt controller on aarch64) are mapped writable, non-executable, with device attributes, downward from the end of the randomized allocator range with an unmapped page between mappings, and are never unmapped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.6 gives device registers no region of their own before DeviceKit owns them; the allocator range is the randomized range for kernel mappings that are not image, stacks, per-CPU or direct map, and its top is far from where the allocator grows.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Reaching registers through the direct map (rejected: the direct map covers memory, and would need cacheable attributes changed for one page).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2272, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
