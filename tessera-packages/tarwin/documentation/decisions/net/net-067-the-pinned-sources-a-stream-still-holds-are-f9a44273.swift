import DocKit

/// DocKit conversion of `NET-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-067 — The pinned sources a stream still holds are TcpReferenceHolds…", path: "tarwin/decisions/net/net-067-the-pinned-sources-a-stream-still-holds-are-f9a44273")
enum DecisionNET067ThePinnedSourcesAStreamStillF9A44273 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The pinned sources a stream still holds are `TcpReferenceHolds` (`tarwin-net/Sources/TarwinNet/TcpReferenceHolds.swift`, compiled by `check-kernel-profile.sh`): a ring of two-word records (source; bytes still unacknowledged) in the order the sources were given, with a `WordMap` from source to record, in words the owner supplies. Acknowledged bytes count against the oldest source and drop it when none remain; a withdrawn source is found through the index and its record is marked, to leave when it reaches the head, so giving, acknowledging and withdrawing are constant and the order of the rest is kept. A source is held once: `enqueueReferencedOutput` refuses a range of a source the stream still holds. A full ring refuses. `TcpReferenceHoldQueue` in `LegacyArrayForms.swift` is the growing form the connection uses until it is converted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile (AC-008, NET-036) allows no allocation, and the connection kept the holds as an array it searched from the front for every withdrawal and shifted for every source finished. Releases are reported by source, so two holds of one source could not be told apart by the application; the worker hands out a new source token for every send, so the refusal restricts no caller.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        A count per source instead of one hold (the release report carries no count, section 21 names one completion per pinned send). Removing a withdrawn record by shifting the ring (cost grows with the sources held).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1970, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
