import DocKit

/// DocKit conversion of `AH-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-009 — HostedSleepBackend blocks the calling host thread in a parking lot keyed by word…", path: "tarwin/decisions/ah/ah-009-hostedsleepbackend-blocks-the-calling-host-thread-in-a-4800c868")
enum DecisionAH009HostedsleepbackendBlocksTheCallingHostThread4800C868 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedSleepBackend` blocks the calling host thread in a parking lot keyed by word address (fixed bucket array, per-word first-in first-out queues). Owner tokens are dense, reused after thread exit, and `ownerCanSpin` is true only while the owner's thread is alive and not blocked in the lot. No priority is propagated. Reader-writer ownership is registered per lock and a release by a thread that registered no such ownership stops the process; an acquisition overlapping the previous owner's not-yet-registered release is accepted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Hosted scheduling priority belongs to the host (HS-010), so there is nothing to donate. kcore registers ownership after the lock word changes, so only an unmatched release is certain misuse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2017, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
