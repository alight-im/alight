import DocKit

/// DocKit conversion of `IP-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-089 — KernelScheduler.serviceOnCPU (tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelDirectSche…", path: "tarwin/decisions/ip/ip-089-kernelscheduler-serviceoncpu-tarwin-ipc-kernel-sources-d11a8792")
enum DecisionIP089KernelschedulerServiceoncpuTarwinIpcKernelSourcesD11A8792 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelScheduler.serviceOnCPU` (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelDirectSchedulerBridge.swift`) is the production scheduler adapter for `ServiceCallMachine.onCPU`. IPC's no-deadline word `.max` becomes the scheduler's nil deadline; a finite deadline uses the scheduler's ordinary tolerance choice for the caller's class. The body receives the processor index as IPC's unsigned word. A nested direct operation, a timed wait entered from idle, or a processor without timer room is the kernel composition's invariant broken, so the adapter takes the scheduler's timer-refusal fault rather than inventing an IPC error. The scheduler's `KernelDirectEnd` is translated case-for-case: `.resumed` to `.resumed`, `.deadline` to `.timeout` and `.cancelled` to `.cancelled`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires the direct switch and deadline cancellation, while `ServiceCallMachine.onCPU` is IPC's boundary and `KernelScheduler.direct` is the lower scheduler's native operation. The two differ only in the representation of no deadline, the processor-index type, the meaning of a refused timer and the result enum; keeping that conversion beside the `DirectSwitchCPU` conformance prevents every kernel composition from writing its own divergent translation. TarwinSched cannot depend on IPC, so the adapter belongs in tarwin-ipc's kernel-composition package. `KernelDirectSchedulerBridgeTests.testDirectOperationEndBecomesTheServiceResumeItNames` proves each scheduler end resumes the service call with the outcome section 16.5 requires.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2719, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
