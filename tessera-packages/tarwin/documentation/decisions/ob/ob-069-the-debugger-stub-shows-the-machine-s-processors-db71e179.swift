import DocKit

/// DocKit conversion of `OB-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-069 — The debugger stub shows the machine's processors as threads: thread n is processor n −…", path: "tarwin/decisions/ob/ob-069-the-debugger-stub-shows-the-machine-s-processors-db71e179")
enum DecisionOB069TheDebuggerStubShowsTheMachineDB71E179 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debugger stub shows the machine's processors as threads: thread `n` is processor `n − 1`, listed by `qfThreadInfo`/`qsThreadInfo` in pages of at most 256, selected with `Hg`, named in the stop reply (`T05thread:<n>;`) when there is more than one, and the register packets (`g`, `G`, `p`, `P`) read and write the selected processor's saved registers. `Hc` and thread −1 select nothing: the stub resumes all processors or none. `p` and `P` take the register's place from the composition (`registerSpan`), which is `DebugTargetArchitecture`'s for the three architectures, the same table its `target.xml` is written from (aarch64 x0 to x30, sp, pc, cpsr; x64 the sixteen general registers, rip, eflags and six selectors; rv64 x0 to x31 and pc). A stub composed with one thread answers as before.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 has the stub stop all CPUs; a debugger can only show what each was doing if each is a thread, and GDB remote has no other notion of a processor. LLDB reads registers one at a time with `p` when a target description is served. One table for layout and description keeps the two from disagreeing. Kernel threads that are not running are not listed: that needs the scheduler's structures and is a debugger-side script's work, not the stub's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 459, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
