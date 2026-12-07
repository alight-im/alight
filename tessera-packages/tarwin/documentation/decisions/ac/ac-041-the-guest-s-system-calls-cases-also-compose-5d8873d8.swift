import DocKit

/// DocKit conversion of `AC-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-041 — The guest's System calls cases also compose the thread, process and job providers that…", path: "tarwin/decisions/ac/ac-041-the-guest-s-system-calls-cases-also-compose-5d8873d8")
enum DecisionAC041TheGuestSSystemCallsCases5D8873D8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's System calls cases also compose the thread, process and job providers that need no image or address space (`ThreadCalls`, `ThreadCurrentCalls`, `ThreadExitCalls`, `ThreadCreationCalls`, `ThreadManagementCalls`, `ThreadControlCalls`, `ProcessExitCalls`, `ProcessControlCalls`, `JobControlCalls`). Each scenario of these calls runs in a kernel of its own, and the scheduler's and memory manager's side of `CallMachine` is a recording model: processor slot to running thread, kicks, stops, starts, exits, the applied policy with a reservation ceiling, and a stack check against the user block with its guard. A thread told to stop leaves when the case brings it to its gate. For a call with no argument a caller can get wrong and no handle to make (`threadYield`, `threadSleep`, `threadTlsBase`, `threadExit`, `processExit`), `invalid-index` is an entry from outside the system library's code, which must be refused with no effect (this narrows AC-040's rule for zero-argument calls to those that make a handle). `objectInfo`, `objectSetName`, `processCreate`, `processStart` and `objectWaitAsync` stay `not-composed`. The acceptance inventory gains the five kernel-buffer stream calls the generated table already had.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §34.1 asks for every call with valid and invalid arguments. A process or job that a scenario ends cannot serve the next scenario, and a shared kernel would make each row depend on the order of the table. No scheduler or memory manager runs threads in the guest, so the calls' requests to them are recorded and their effects read from the kernel's own state (gates, TERMINATED signals, pool counts, admission) instead of being assumed. §10.1 rule 1 is the only refusal the spec gives a call such as `Thread.yield`; a full handle table means nothing to it. The info topics of process, thread and job objects are written from execution records the task space does not yet offer to a composing kernel, and process creation needs an image and an address space; marking either passed without them would be a hardcoded success (§1.4).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2242, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
