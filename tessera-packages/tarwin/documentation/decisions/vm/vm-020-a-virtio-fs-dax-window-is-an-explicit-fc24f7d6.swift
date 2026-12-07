import DocKit

/// DocKit conversion of `VM-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-020 — A virtio-fs DAX window is an explicit composition object.", path: "tarwin/decisions/vm/vm-020-a-virtio-fs-dax-window-is-an-explicit-fc24f7d6")
enum DecisionVM020AVirtioFsDaxWindowIsFC24F7D6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A virtio-fs DAX window is an explicit composition object. When present it is shared-memory region ID zero, page-aligned after the BAR0 transport registers and described by one exact `virtio_pci_cap64`; FUSE_SETUPMAPPING and FUSE_REMOVEMAPPING are device operations, not opaque folder requests. The folder service resolves the session file/handle beneath its picker grant and atomically exchanges complete pinned extent sets with translation invalidation. All three offsets/lengths use the negotiated log2 alignment; entries overlapping inside one REMOVEMAPPING are invalid because one atomic batch must not depend on entry order. Unmapped window bytes never expose stale file contents, scalar writes preflight writability for every byte, and device reset, re-INIT or DESTROY drops every mapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires DAX windows but leaves PCI placement, host pinning, batch overlap and session teardown composition to tvmm. Exact atomic extent replacement prevents a guest-visible mapping from existing without validated picker authority or from surviving the handle lifetime that authorized it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 330, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
