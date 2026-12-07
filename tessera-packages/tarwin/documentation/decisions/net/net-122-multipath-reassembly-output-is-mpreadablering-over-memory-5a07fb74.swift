import DocKit

/// DocKit conversion of `NET-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-122 — Multipath reassembly output is MpReadableRing over memory fixed at pipe creation and…", path: "tarwin/decisions/net/net-122-multipath-reassembly-output-is-mpreadablering-over-memory-5a07fb74")
enum DecisionNET122MultipathReassemblyOutputIsMpreadableringOver5A07FB74 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Multipath reassembly output is `MpReadableRing` over memory fixed at pipe creation and sized to the initial receive budget. The session receive budget never exceeds that storage; atomic admission of a whole mapping happens before bytes enter the session plane, emission into the ring is a proof rather than growth, and a ring refusal is owner-geometry damage rather than wire loss. Fast Open adoption preflights the destructive prefix transfer against ring room before anything commits. `adoptReceiveBufferLimit` answers false when fixed memory cannot honor the adopted capacity, leaving the smaller safe budget in force because unadmitted bytes remain inside the subflow receive window. `MpReadableStore` is the intermediate hosted owner until the rest of the pipe conversion makes the memory composition-supplied.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 21 requires bounded multipath receive memory without losing forward progress, while kernel-profile memory must be exact owner geometry rather than lazy array growth. A fixed ring makes admission, memory occupancy and read cost exact and ends quadratic head removal; refusing an oversized adopted budget is safe because flow control still holds unadmitted bytes in the subflow window. Test: `MpPipeTests.testAdoptReceiveBufferBeyondCreationMemoryIsRefused`; allocation-free compile: `MpReadable` in `check-kernel-profile.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 85, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
