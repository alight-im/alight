import DocKit

/// DocKit conversion of `IM-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-028 — The preempting timer is the processor's own comparator, programmed in counter units and…", path: "tarwin/decisions/im/im-028-the-preempting-timer-is-the-processor-s-own-427c1d3a")
enum DecisionIM028ThePreemptingTimerIsTheProcessor427C1D3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The preempting timer is the processor's own comparator, programmed in counter units and disarmed while only the idle thread is left: the EL2 physical timer (PPI 26) through the GICv3 the device tree names on aarch64, the supervisor comparator of Sstc on rv64, the local APIC in x2APIC TSC-deadline mode (vector 32) on x64. The timer interrupt runs on the exception stack and only requests thread work; the trap exit runs the reschedule on the interrupted thread's stack. A processor without the named timer is refused, with no fallback to another timer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §12.7 asks for a tickless per-processor timer and §12.9 for preemption at interrupt exit; switching threads on the exception stack would leave it in use by a suspended thread.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        A periodic tick (rejected by §12.7); legacy PIT/HPET or the SBI timer call as fallbacks (rejected: outside the §5.1 baselines).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2271, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
