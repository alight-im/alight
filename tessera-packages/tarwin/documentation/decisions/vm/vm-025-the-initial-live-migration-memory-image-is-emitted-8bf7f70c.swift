import DocKit

/// DocKit conversion of `VM-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-025 — The initial live-migration memory image is emitted as an explicit complete page extent…", path: "tarwin/decisions/vm/vm-025-the-initial-live-migration-memory-image-is-emitted-8bf7f70c")
enum DecisionVM025TheInitialLiveMigrationMemoryImage8BF7F70C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The initial live-migration memory image is emitted as an explicit complete page extent, not by fabricating an all-dirty bitmap. The emitter walks the machine's page range directly, splits only at the revision-1 payload bound, validates every exact architectural page before frame construction, and materializes no run list or migration-history collection. Dirty bitmaps remain the representation for incremental precopy rounds after that initial image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires live migration but does not specify how clean memory reaches the destination. Treating every page as dirty would add a sender-side bitmap as large as the guest solely to represent coverage already known by construction, and would blur the distinct initial-copy and incremental-copy operations. Direct extent emission has the same wire bytes and bounded memory behavior while keeping dirty logging strictly incremental.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1500, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
