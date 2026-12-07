import DocKit

/// DocKit conversion of `IP-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-084 — Section 10.5 rule 2 gives a system service \"a dedicated polling CPU\" and does not say…", path: "tarwin/decisions/ip/ip-084-section-10-5-rule-2-gives-a-system-57f02435")
enum DecisionIP084Section105Rule2Gives57F02435 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 10.5 rule 2 gives a system service "a dedicated polling CPU" and does not say how the kernel keeps the grant or which ports it covers. `KernelPollSpace` and `KernelRingPoller` (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingPolling.swift`) drive `ringPollPass` from the native port space. Choices: (1) every ring port is enrolled under its owner process when `KernelPortContext.createRingPort` makes it, whether or not the process holds a CPU, and is withdrawn by `KernelPortSpace.settle` (new `shut` callback) when its queue is shut, so a grant covers the rings that exist and those made later; a ring port the directory has no room for is refused with status 30; (2) a grant keeps one kernel reference to the process object, dropped when the directory releases the CPU, and a pass holds its own, so the process state a turn locks is never recycled under the polling CPU; (3) a turn runs under the service's handle-table lock and then the port's, with the polling thread's machine, and the operations still run in the submitting process because every backend call is handed the port's owner; (4) the polling CPU carries out pending port closes after each pass; (5) the kernel revokes on `CallMachine.terminated` and when the Power policy says so; no system call grants a CPU (the spec defines none); (6) in a kernel whose rings carry channel operations the CPU runs `KernelRingChannelPoller`: a turn parks `Channel.write`, `Channel.read` and joined `Channel.call` records as a `Port.enter` turn does, and after every turn, with no lock held, the CPU drains the port through the service's `KernelRingPortContext`, so the operations complete in submission order and a call's reply is delivered although the service has no thread in the kernel; the composition's `RingPollChannels` builds that context on the polling thread, with user memory that reaches the service's address space, and a drain may wait for one of the service's pages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2545, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
