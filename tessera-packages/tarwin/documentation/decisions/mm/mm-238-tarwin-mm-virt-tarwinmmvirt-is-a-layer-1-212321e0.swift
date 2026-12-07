import DocKit

/// DocKit conversion of `MM-238` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-238 — tarwin-mm/virt (TarwinMMVirt) is a layer-1 package beside tarwin-mm: the…", path: "tarwin/decisions/mm/mm-238-tarwin-mm-virt-tarwinmmvirt-is-a-layer-1-212321e0")
enum DecisionMM238TarwinMmVirtTarwinmmvirtIsA212321E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-mm/virt` (`TarwinMMVirt`) is a layer-1 package beside `tarwin-mm`: the architecture-neutral fault path coordinator of section 13.5. It consumes mapping and backing snapshots from the memory owner, keys revocation and handoff by exact backing storage rather than by the object page that first faulted (one copy-on-write frame may back entries in several clone objects), orders revocation before copy-on-write/private-file replacement and before pager write upgrades, reverse-indexes every published CPU or device translation by exact backing and consumer, reserves reverse-index capacity before publication, and gates backing-storage handoff so compression, swap, purge, decommit, destruction or a private copy can touch a frame or release a pager lease only after the required translations are gone. CPU and shared-virtual-addressing device consumers are distinct relations even when they use one process page table. Coordination storage is fixed and caller-pinned; exhaustion is a configuration failure, never an unindexed translation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.5 names the backing cases but does not state ownership ordering across CPU and device translations; section 13.12 requires device page requests to follow the same permissions, and section 36.1 does not name this coordination package. Keeping it at layer 1 preserves the boundary: `tarwin-mm` remains object and address-space authority, architecture packages remain translation authorities, and this package proves only ordering and ownership. Exact backing keys are required because object-page identity alone cannot unite clone aliases or distinguish the private replacement frame a copy publishes. Fixed storage follows the kernel allocator boundary; a writable translation without reverse-index state could otherwise escape copy-on-write revocation indefinitely.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2980, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
