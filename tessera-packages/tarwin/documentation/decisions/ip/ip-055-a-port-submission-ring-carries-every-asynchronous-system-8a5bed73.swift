import DocKit

/// DocKit conversion of `IP-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-055 — A port submission ring carries every asynchronous system call, not only the core object set of IP-011.", path: "tarwin/decisions/ip/ip-055-a-port-submission-ring-carries-every-asynchronous-system-8a5bed73")
enum DecisionIP055APortSubmissionRingCarriesEvery8A5BED73 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A port submission ring carries every asynchronous system call, not only the core object set of IP-011. Opcode namespace one is "asynchronous call": bits 0...23 are the train's call number, and the record holds the call's operands in order without the trailing `(port, key)` pair — the first in the object lane, the next four in the argument lanes; a call with more than five such operands puts the address of an Appendix A.3 argument block with the rest in the last lane. As in IP-013 the ring's own port is the destination and the key lane the key; the deadline lane is the call's timeout where it has one. `CorePortRingWork` (`tarwin-ipc/Sources/TarwinIPCObservers/RingExecution.swift`) hands such a record to `PortRingAsyncCallBackend.submitCall` with the ring port's queue held, so the package that implements the call as a system call decodes the same operands, reserves the completion in that queue instead of resolving a port handle, and returns `submitted`, `capacity` (the record stays in the ring) or a terminal result with the call's completion kind. A call that has a core opcode (Object.waitAsync, Timer.set, Timer.setPeriodic, Channel.call, Channel.write, Channel.read), a number the train does not assign, and any call no backend carries complete `Unsupported` with kind User; the first two never reach a backend. The other namespaces stay unassigned and complete `Unsupported`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.5 lists I/O beside timers, waits and channel operations as what LibTessera writes to the submission ring, and LibTessera section 2.4 gives every asynchronous call the same shape, `(port, key)` last. IP-011 left the nonzero namespaces to be assigned beside each ring protocol, and the interpreter completed all of them `Unsupported`, so no file or network operation could be submitted without a system call. Numbering ring operations by the call number the train already assigns needs no second registry that could drift from the system-call table, and reusing the system call's operand order lets one decoder serve both entries. One encoding per operation keeps a malformed ring from reaching the same backend by two routes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1785, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
