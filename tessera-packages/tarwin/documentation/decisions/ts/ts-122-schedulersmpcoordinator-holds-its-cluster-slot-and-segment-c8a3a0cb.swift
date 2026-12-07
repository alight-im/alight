import DocKit

/// DocKit conversion of `TS-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-122 — SchedulerSMPCoordinator holds its cluster, slot and segment tables inline for 4,096…", path: "tarwin/decisions/ts/ts-122-schedulersmpcoordinator-holds-its-cluster-slot-and-segment-c8a3a0cb")
enum DecisionTS122SchedulersmpcoordinatorHoldsItsClusterSlotAndC8A3A0CB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `SchedulerSMPCoordinator` holds its cluster, slot and segment tables inline for 4,096 CPUs, some 57 KiB, and section 8.3 gives a kernel thread a 32 KiB or 24 KiB stack; the spec does not say how the coordinator comes to exist. `SchedulerSMPCoordinator.compose(at:cpus:board:)` composes it in the caller's storage: the tables are initialized there and laid out in place, and a refused topology leaves the storage uninitialized. `init?(cpus:board:)` stays, with the same validation and layout, for hosted callers and for boot code on a stack sized for it. `tests/StackFrames.swift` now instantiates the in-place composition and the frequency pass, so `tests/bootstrap-stack.sh` holds both to the 4 KiB static frame on three instruction sets, and the multiprocessor scheduling probes compose in place.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Measured when the stack gate first instantiated the coordinator: `init?` had a 65,760-byte static frame on aarch64 and a caller binding its result 131,328 bytes, because the failable initializer builds the value before it is moved into the optional. A kernel that composed its coordinator the only way the package offered would have overrun its stack at boot. Caller-supplied table storage would also remove the size, but changes every operation's access path for a value that is composed once.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2457, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
