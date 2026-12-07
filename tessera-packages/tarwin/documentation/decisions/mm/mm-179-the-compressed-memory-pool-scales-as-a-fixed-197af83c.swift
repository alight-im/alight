import DocKit

/// DocKit conversion of `MM-179` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-179 — The compressed-memory pool scales as a fixed caller-provisioned array of base-page…", path: "tarwin/decisions/mm/mm-179-the-compressed-memory-pool-scales-as-a-fixed-197af83c")
enum DecisionMM179TheCompressedMemoryPoolScalesAs197AF83C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The compressed-memory pool scales as a fixed caller-provisioned array of base-page shards rather than as one growable segment. Each shard independently owns at most 64 compressed blocks and compacts only its own wired page; a caller-owned max-heap keyed by exact shard free bytes chooses store placement in logarithmic shard count, while three intrusive 256-bucket age indexes track all live blocks, lz4 recompression candidates and privately held swap candidates. Candidate retry uses the stable serialized-scan cursor form, so slot identities past 63 never use the original one-page compatibility bitmask.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.6 and 13.7 require compression, background recompression and swap of cold compressed pages at system memory scale but do not specify compressed-pool representation. A single base page with 64 slots is not a system-wide compressed memory pool, while scanning every shard or slot for placement and candidates violates Tarwin's scale rule. Fixed shards preserve bounded compaction and no implicit allocation; heap and age-index membership make operation cost depend on the selected item or logarithmically on provisioned compressed capacity rather than on object, page or compressed-history volume.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1597, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
