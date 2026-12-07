import DocKit

/// DocKit conversion of `TA-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-028 — HostProcess is the exclusive hosted child-process launch owner.", path: "tarwin/decisions/ta/ta-028-hostprocess-is-the-exclusive-hosted-child-process-launch-18865760")
enum DecisionTA028HostprocessIsTheExclusiveHostedChild18865760 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostProcess` is the exclusive hosted child-process launch owner. It spawns through `posix_spawn` with no inherited file descriptors, an empty environment, an empty signal mask and default resettable dispositions; starts suspended by default; requires a borrowed send right installed as the child's bootstrap special port; and lets its owner register the process-exit edge before resumption. A launch given an exception send right installs it in the same spawn as the child's task exception set in the `EXCEPTION_DEFAULT` plus `MACH_EXCEPTION_CODES`/`ARM_THREAD_STATE64` form `HostExceptionPort` serves, so the first user instruction cannot fault before its handler exists. `resume` is a one-shot edge, `terminate` never hides the later status, `reap` is nonblocking and caches the exact wait status once, an externally reaped or recycled process number is refused, and destroying an unreaped owner kills and reaps its child.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A hosted Tarwin task cannot inherit the spawning worker's descriptors, environment, signal mask, ignored dispositions or ambient bootstrap namespace without violating process isolation, and an exit edge or exception handler registered after user code is already running can miss the event it exists to supervise. Suspension plus mandatory bootstrap and spawn-time exception rights makes the ordering explicit without giving the parent ownership of either child right. Exact nonblocking reap ownership prevents a recycled PID from becoming evidence, while destructor kill-and-reap keeps neither a running child nor a zombie outside Tarwin ownership. Tests: launch environment/bootstrap/exception/exit ordering, termination and validation cases; `HostProcessBenchmarks` compares ordinary and exception-port launch cost beside unrelated live processes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 21, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
