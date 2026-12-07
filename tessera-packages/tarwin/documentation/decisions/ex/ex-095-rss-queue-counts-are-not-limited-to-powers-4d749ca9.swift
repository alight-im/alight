import DocKit

/// DocKit conversion of `EX-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-095 — RSS queue counts are not limited to powers of two.", path: "tarwin/decisions/ex/ex-095-rss-queue-counts-are-not-limited-to-powers-4d749ca9")
enum DecisionEX095RssQueueCountsAreNotLimited4D749CA9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        RSS queue counts are not limited to powers of two. A power-of-two count uses the low hash bits directly, matching the existing RssKey fast path. Any other count requires the interface registration's indirection table: the same low hash bits choose a power-of-two-sized slot vector whose entries name hardware queues. Entries outside the queue range, empty or non-power-of-two table shapes are invalid registration.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 21.4 requires receive-side scaling for the hardware queues that exist and does not restrict hardware to power-of-two queue counts. Hash bits cannot directly name three or another non-power-of-two count without either modulo bias or an invented redistribution rule. An indirection table is the natural steering fact the driver already programs for RSS hardware: it preserves the hash's uniform low-bit selection while making the queue mapping explicit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 787, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
