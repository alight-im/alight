import DocKit

/// DocKit conversion of `DV-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-074 — virtio-balloon free-page hinting is a conservative ownership round rather than a stream…", path: "tarwin/decisions/dv/dv-074-virtio-balloon-free-page-hinting-is-a-conservative-c37cbe29")
enum DecisionDV074VirtioBalloonFreePageHintingIsC37CBE29 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        virtio-balloon free-page hinting is a conservative ownership round rather than a stream of independent page publications. A non-reserved `free_page_hint_cmd_id` admitted after no active round, or after the driver's own committed STOP completion, starts one round. The first committed page batch carries the command identifier as a separate four-byte output; continuation batches carry only scatter-gather input pages because the active command already heads the free-page queue stream; completion carries STOP as another four-byte output, or command-plus-STOP as two separate outputs when the round has no pages. Hinted pages must be exact untracked 4 KiB guest physical pages, may not overlap balloon or reporting ownership, remain unusable until DONE even though virtio permits initialized early reuse, and roll back with the command-publication bit when atomic publication fails. Device STOP invalidates the round without releasing pages; DONE releases every hinted page in submission order as uninitialized free memory through an insertion-ordered index rather than scanning unrelated ownership.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio specification defines command IDs, output sizes, STOP/DONE and optional early release, but not the Swift driver's ownership boundary or how conservative the memory manager may be. Early release is explicitly optional, while incorrect reuse before DONE would require an initialization protocol the memory-manager integration does not yet have; withholding pages until DONE is therefore the smallest correct ownership rule. Indexing only hinted pages keeps completion cost proportional to the answer rather than to the balloon population. The transport still owns descriptor layout, DMA pinning and notification timing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1647, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
