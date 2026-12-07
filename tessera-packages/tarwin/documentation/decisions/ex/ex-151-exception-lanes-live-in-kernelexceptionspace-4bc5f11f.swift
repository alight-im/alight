import DocKit

/// DocKit conversion of `EX-151` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-151 — Exception lanes live in KernelExceptionSpace (TarwinCallKernel): a lane is a subject (a…", path: "tarwin/decisions/ex/ex-151-exception-lanes-live-in-kernelexceptionspace-4bc5f11f")
enum DecisionEX151ExceptionLanesLiveInKernelexceptionspace4BC5F11F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Exception lanes live in `KernelExceptionSpace` (`TarwinCallKernel`): a lane is a subject (a thread, a process or a job by koid, or the system) and the handler object its messages are offered to, in a caller-pinned pool found through a hash of the subject; the space holds one reference to each handler. A handler must be a channel (`notAChannel` otherwise): the spec names an exception channel, and the end of a lane's subject then never destroys another lane's subject, which keeps object destruction free of unbounded recursion (TARWIN-K0002). Lanes and exchanges are under one spin lock (class 24), taken inside a process's lock and the job-tree lock and outside a wait table's bucket lock, and never held while a reference is dropped. `bind` replaces a lane's handler and refuses a terminated thread or process; a lane is removed when its thread stops, when its process terminates, and when its subject's object is destroyed (`KernelTaskSpace.retire`, which now takes the machine), so the pool holds lanes of live subjects only. `bind` and `unbind` are kernel entries: the provider that resolves a handle and checks its rights (the process's `Crash.setReporter`, a `Debug` resource holder attaching to a process or a job, the system crash handler at boot) calls them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.4 names four kinds of exception channel and says nothing of where they are kept or when they end. LibTessera names `Crash.setReporter` and the `Debug` resource and no call that sets a thread's or a job's channel, so the registry is the kernel's and the calls that fill it stay with the providers that own those handles. Keeping the handler as an object header keeps the channel's representation in the IPC package.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 941, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
