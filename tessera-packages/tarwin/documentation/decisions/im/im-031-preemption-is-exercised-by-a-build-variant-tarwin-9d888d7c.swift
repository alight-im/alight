import DocKit

/// DocKit conversion of `IM-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-031 — Preemption is exercised by a build variant: TARWIN_KERNEL_PREEMPT_PROBE=1 compiles the…", path: "tarwin/decisions/im/im-031-preemption-is-exercised-by-a-build-variant-tarwin-9d888d7c")
enum DecisionIM031PreemptionIsExercisedByABuild9D888D7C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Preemption is exercised by a build variant: `TARWIN_KERNEL_PREEMPT_PROBE=1` compiles the composition module with two threads that never yield and each wait for the other's counter to advance eight times; `boot-check.sh <arch> <dir> - preempt` passes when the image publishes stage word 6 (`preempted`), which only timer preemption in both directions can produce. The released image has no such code.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Same reasoning as IM-025: the property has to be shown on the linked image and an idle kernel shows no switch.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Counting interrupts from the emulator log (rejected: an interrupt taken is not a thread switched).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2274, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
