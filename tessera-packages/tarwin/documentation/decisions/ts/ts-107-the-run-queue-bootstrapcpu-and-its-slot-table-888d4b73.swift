import DocKit

/// DocKit conversion of `TS-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-107 — The run queue (BootstrapCPU) and its slot table are address-only: each holds a…", path: "tarwin/decisions/ts/ts-107-the-run-queue-bootstrapcpu-and-its-slot-table-888d4b73")
enum DecisionTS107TheRunQueueBootstrapcpuAndIts888D4B73 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The run queue (`BootstrapCPU`) and its slot table are address-only: each holds a zero-size `@_rawLayout` member, so the compiler initializes and borrows them where they live. The queue's extended initializers cannot fail; the owner asks `BootstrapCPU.canExtend(by:)` first and refuses storage it rejects. The owner holds the queue or heart as a stored property or a global, which is initialized in place; `pointer.initialize(to:)` and a failable initializer each build one more queue-sized value on the caller's stack. `tarwin-sched/tests/bootstrap-stack.sh` holds every function of the module, and of the heart it instantiates in `tests/StackFrames.swift`, to a 4 KiB static frame on the three ISAs. `TarwinSched` therefore needs the `RawLayout` feature wherever its sources are compiled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 gives a thread a 24 KiB kernel stack on x64 and rv64 and 32 KiB on aarch64. As a loadable 19.8 KiB structure the queue's initializer had a 19.8 KiB frame over a 16.4 KiB slot-table frame, the failable extended initializer a 59.5 KiB frame, and `forEachOccupiedSlot` copied the 16.4 KiB inline tier to read one identity (measured with `-fstack-usage`; the x64 deadline probe overflowed a 64 KiB stack building one queue). The marker removes every one of those frames without changing the queue's layout or its operations; the largest frame left in the module is 2.3 KiB.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1617, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
