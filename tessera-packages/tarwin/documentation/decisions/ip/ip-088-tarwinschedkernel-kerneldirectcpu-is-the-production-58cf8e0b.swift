import DocKit

/// DocKit conversion of `IP-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-088 — TarwinSchedKernel.KernelDirectCPU is the production implementation of IPC's…", path: "tarwin/decisions/ip/ip-088-tarwinschedkernel-kerneldirectcpu-is-the-production-58cf8e0b")
enum DecisionIP088TarwinschedkernelKerneldirectcpuIsTheProduction58CF8E0B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinSchedKernel.KernelDirectCPU` is the production implementation of IPC's `DirectSwitchCPU`; `KernelDirectSchedulerBridge` in `tarwin-ipc/kernel` states the conformance there. Every operation except the fused reply already has the IPC boundary's exact name and shape. `replyAndWaitResult` converts the scheduler's own `ReplyWait` case-for-case: failure and ordinary reply are terminal states, and a parked result carries the same receiver token forward unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires direct same-CPU switching and scheduling-context donation, while IP-082 requires the replying server to be parked for its next request. TarwinSched is a lower layer and cannot depend on IPC, so the conformance cannot live in the scheduler. Putting the one retroactive conformance in IPC's kernel-composition package keeps every kernel from duplicating the transition or accidentally using the boundary's weaker fallback. The conversion itself is constant-time; all thread-state cost stays in the production scheduler, which `tarwin-sched` already benchmarks. `KernelDirectSchedulerBridgeTests` proves failed, replied and parked outcomes remain distinct and that a parked outcome preserves the receiver's service and thread identity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2718, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
