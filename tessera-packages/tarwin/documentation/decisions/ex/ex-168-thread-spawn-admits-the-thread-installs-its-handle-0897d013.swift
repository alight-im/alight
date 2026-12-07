import DocKit

/// DocKit conversion of `EX-168` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-168 — Thread.spawn admits the thread, installs its handle and makes it runnable in one step…", path: "tarwin/decisions/ex/ex-168-thread-spawn-admits-the-thread-installs-its-handle-0897d013")
enum DecisionEX168ThreadSpawnAdmitsTheThreadInstalls0897D013 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.spawn` admits the thread, installs its handle and makes it runnable in one step under the process's lock (`KernelTaskContext.admit`, which `Thread.create` shares), so no other thread sees it created and not started. The class is the one the options give, not the creator's: above the job's QoS ceiling it is `AccessDenied` (status 4), as `Thread.setQos` answers; `Realtime` without `scheduling.realtime` is `NotEntitled`, and with it `NotSupported`, because a thread that is only being made has no reservation, which `Thread.setRealtime` makes. Both are decided before a thread object or a region exists. A process that is exiting takes no thread: `BadState` (23). `ThreadSpawnOutcome` gains `denied` and `badState`. A detached spawn installs no handle, returns 0 and so is not bounded by the handle table; the job's thread limit still bounds it. The thread's diagnostic name is set from the options before it is published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 7.3 lists OutOfMemory, QuotaExceeded and NotEntitled and is silent on the ceiling and on an exiting caller; section 11.1 makes the ceiling a job policy and section 11.5 ends thread creation at exit. The hosted kernel answers an entitled realtime spawn the same way.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 958, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
