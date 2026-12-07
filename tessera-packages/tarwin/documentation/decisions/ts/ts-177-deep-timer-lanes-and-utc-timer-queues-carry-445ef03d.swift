import DocKit

/// DocKit conversion of `TS-177` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-177 — Deep timer lanes and UTC timer queues carry interrupt-safe forms of every…", path: "tarwin/decisions/ts/ts-177-deep-timer-lanes-and-utc-timer-queues-carry-445ef03d")
enum DecisionTS177DeepTimerLanesAndUtcTimer445EF03D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deep timer lanes and UTC timer queues carry interrupt-safe forms of every thread-context mutation-and-replan operation. Each `*Interrupts` form masks interrupts through a caller-supplied architecture mask before the mutation begins and restores the exact caller token only after the mutation, every republication and the comparator program have all completed, including when the mutation itself is refused. UTC arming, rearming and cancellation are composed with projection publication and comparator replanning as one operation (`armAndReplan` and its parallels), validated fail-closed against the lane's live Boot registration before any mutation. Masking is the complete same-CPU exclusion for a per-CPU lane; remote-CPU mutation still uses the remote-kick evidence, and the unmasked forms remain for callers holding outer interrupt exclusion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The lane and queue documentation required every caller to serialize mutation, publication and comparator programming with per-CPU interrupt masking, but that discipline was impossible to observe or enforce at the package boundary, and a caller that masked only the queue mutation — or forgot the mask entirely — let the comparator interrupt drain, republish and reprogram the same lane underneath the interrupted thread-context operation, which then resumed with stale queue, center and comparator state. Because a lane is a per-CPU object whose only cross-context contention is same-CPU thread-versus-interrupt, masking is not merely a guard but the complete mutual exclusion, exactly as SY-037 to SY-041 established for the synchronization primitives. UTC composition had the additional gap that arming, projection publication and comparator replanning were three separate calls no caller could be forced to keep atomic; the composed forms close that window structurally. Tests: `InterruptFormTests` ordering and refusal cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 210, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
