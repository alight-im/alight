import DocKit

/// DocKit conversion of `NET-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-065 — The mappings a subflow has bound and its peer has not acknowledged at the subflow level…", path: "tarwin/decisions/net/net-065-the-mappings-a-subflow-has-bound-and-its-8bb00390")
enum DecisionNET065TheMappingsASubflowHasBound8BB00390 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The mappings a subflow has bound and its peer has not acknowledged at the subflow level are `MpMappingRing` (`tarwin-net/Sources/TarwinNet/MpMappings.swift`, compiled by `check-kernel-profile.sh`): two-word records (data sequence number; subflow sequence number, DATA_FIN and length) in a ring in words the owner supplies, in order of subflow sequence number. A mapping is bound only at or after the end of the last one, and a mapping that starts earlier, is longer than 2^30 units or does not fit is refused, so `assignMapping` returns false for it. The mapping a segment starts and whether a segment continues a published mapping are found by bisection; the mappings an acknowledgment covers are dropped from the head. `MpMappingQueue` in `LegacyArrayForms.swift` is the growing form the connection uses until it is converted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21 puts TCP, and with it MPTCP subflows, in the kernel, and the kernel profile (AC-008, NET-036) allows no allocation. The connection kept the table as an array it read in full for every segment it built and rebuilt in full on every drain of acknowledged mappings, so a segment cost more the more mappings were unacknowledged. A subflow binds at its next sequence number, which never goes back, so order and non-overlap are the scheduler's contract (RFC 8684 section 3.3.1) rather than a new restriction.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        A `WordMap` keyed by subflow sequence number (finds a start but not the mapping a mid-mapping retransmission continues, and has no order for acknowledgment). Keeping the mapping in the flight record (a mapping is bound before its flight exists and survives the flight being split for retransmission).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1968, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
