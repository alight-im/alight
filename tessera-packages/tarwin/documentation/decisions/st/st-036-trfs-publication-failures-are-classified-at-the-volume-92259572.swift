import DocKit

/// DocKit conversion of `ST-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-036 — TRFS publication failures are classified at the volume boundary before capability…", path: "tarwin/decisions/st/st-036-trfs-publication-failures-are-classified-at-the-volume-92259572")
enum DecisionST036TrfsPublicationFailuresAreClassifiedAt92259572 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS publication failures are classified at the volume boundary before capability errors are formed: exhausting the append-only v1 high-water mark records `spaceExhausted` and maps to NoSpace, while media/write/flush failure records `media` and remains an operation failure. Every attempted mutation starts a fresh classification, including read-modify-write operations whose merge read can fail before a copy-on-write page is appended.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS v1 says capacity must return an error and never overwrite committed sectors, while LibTessera exposes NoSpace separately from internal operation failure. Boolean publication results alone erased that distinction, and a stale capacity result could otherwise misclassify a later media or integrity failure. Keeping the root cause with the volume transaction preserves exact error semantics without changing the authenticated on-disk format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1540, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
