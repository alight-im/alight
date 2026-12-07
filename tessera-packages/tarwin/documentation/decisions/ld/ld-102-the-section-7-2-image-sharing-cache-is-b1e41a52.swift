import DocKit

/// DocKit conversion of `LD-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-102 — The section 7.2 image-sharing cache is a fixed-capacity intrusive AVL keyed by the…", path: "tarwin/decisions/ld/ld-102-the-section-7-2-image-sharing-cache-is-b1e41a52")
enum DecisionLD102TheSection72ImageSharingB1E41A52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The section 7.2 image-sharing cache is a fixed-capacity intrusive AVL keyed by the exact authenticated image digest plus independently established running train triple. Acquisition is serialized by the loader lock: an exact hit increments the reference count without invoking the backing producer, while a miss installs one nonzero opaque memory-system backing token. Zero-reference entries remain cached and only the memory owner may evict them, so backing can never disappear beneath a process and lookup, insertion and eviction stay logarithmic without kernel allocation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 requires per-train sharing of verified ready images but does not define cache identity, indexing or lifetime. Using the running train rather than image-controlled train bytes preserves the security boundary; an opaque backing token keeps physical-page ownership in the memory system, while reference-aware reuse is the smallest contract that makes sharing observable instead of duplicating backing per process.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1454, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
