import DocKit

/// DocKit conversion of `NET-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-126 — Pending first-transmission assignments of the multipath pipe live in MpPendingTable…", path: "tarwin/decisions/net/net-126-pending-first-transmission-assignments-of-the-multipath-e088a4c3")
enum DecisionNET126PendingFirstTransmissionAssignmentsOfTheE088A4C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Pending first-transmission assignments of the multipath pipe live in `MpPendingTable`, fixed owner-supplied words formatted at pipe creation with exactly one entry per subflow the integrity registry can hold. An entry carries the subflow id, mapping data-sequence position, payload length, DATA_FIN bit and installation bit; it deliberately stores neither a payload copy nor a raw pointer. Service reconstructs a checked ring view through `MpSendStream.payloadView`, whose issued-chunk and unfreed-prefix proofs keep those bytes lent while the assignment exists. Shortening an unpublished assignment rewrites the fixed mapping entry and re-lends the shortened view, and removal before scheduler-failure reinjection remains explicit. Correct pipe geometry never grows the table because service holds at most one entry per live subflow and removal precedes id reuse. `MpPendingStore` is the intermediate hosted owner until the whole pipe layout exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The old pending-service dictionary copied or retained payload references outside the scheduler's ownership proof. That both hid fixed memory occupancy and created a lifetime question the stream's both-levels rule already answered: a pending assignment cannot complete its subflow acknowledgement, and acknowledged bytes cannot be reused before data acknowledgement. Lending validated ring bytes is therefore exact ownership rather than an optimization. Tests: `MpPendingTable` fixed-capacity, shortening, removal and pipe service cases; allocation-free compile in `check-kernel-profile.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 53, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
