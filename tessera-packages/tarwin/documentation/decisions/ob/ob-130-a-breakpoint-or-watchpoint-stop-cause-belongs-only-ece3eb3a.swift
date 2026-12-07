import DocKit

/// DocKit conversion of `OB-130` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-130 — A breakpoint or watchpoint stop cause belongs only to the processor the architecture names in machineStopped.", path: "tarwin/decisions/ob/ob-130-a-breakpoint-or-watchpoint-stop-cause-belongs-only-ece3eb3a")
enum DecisionOB130ABreakpointOrWatchpointStopCauseECE3EB3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A breakpoint or watchpoint stop cause belongs only to the processor the architecture names in `machineStopped`. `RemoteStop` records that owner beside the cause; `?` carries the machine halt cause and names the owning processor as the halt thread when one is known without inventing a thread when none is; `qThreadStopInfo` reports the exact `swbreak`, `hwbreak`, `watch`, `rwatch` or `awatch` evidence only for that processor and reports the other frozen processors as generic debug halts. A protocol interrupt remains machine-wide signal 2, and an omitted thread remains the one processor of a one-processor composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-121 made stop causes exact for the eventing processor, but a session-wide later stop query reused the same cause for every processor. On a multiprocessor boot failure that manufactured evidence: a watchpoint firing on one CPU appeared to have fired on every CPU, with the same address, destroying the distinction a debugger needs between the faulting processor and processors merely frozen by stop-all. Keeping the owner in the stop session preserves exact evidence without inventing a protocol cause for a CPU that never trapped. Tests: `Transport` exact-owner and unowned multiprocessor stop-cause cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 26, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
