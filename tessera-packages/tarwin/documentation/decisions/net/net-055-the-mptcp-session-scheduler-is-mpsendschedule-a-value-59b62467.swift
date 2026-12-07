import DocKit

/// DocKit conversion of `NET-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-055 — The MPTCP session scheduler is MpSendSchedule, a value holding the send stream…", path: "tarwin/decisions/net/net-055-the-mptcp-session-scheduler-is-mpsendschedule-a-value-59b62467")
enum DecisionNET055TheMptcpSessionSchedulerIsMpsendschedule59B62467 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The MPTCP session scheduler is `MpSendSchedule`, a value holding the send stream (NET-054) and the coupled congestion state, over one `MpScheduleStorage` of the owner's: the stream's ring and words, the coupled paths, and two flight words per subflow (its id; the payload bytes scheduled on it that its TCP has not acknowledged, with the backup marking in the top bit). Registering a subflow beyond the storage is refused. A subflow's flight counts every chunk assigned to it, by either assignment call, and falls when the chunk is acknowledged by that subflow (the stream reports the chunk's payload, once), when an unpublished chunk is shortened, and to zero when the subflow fails. A backup marking is of a registered subflow and goes when the subflow is removed. `MpScheduler` is the growing form; it keeps a marking given before its subflow registers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 mandates MPTCP and RFC 8684 §3.3 leaves the scheduler to the implementation. Fixed storage is what the kernel profile requires (NET-036). The old scheduler kept a dictionary from data sequence to chunk size that only window-aware assignments filled and any subflow's acknowledgment emptied, so a flight could be released by the wrong subflow and a sequence rescheduled after a failure overwrote its entry; taking the size from the chunk itself removes the table and both errors.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 8.2, 36
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1958, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
