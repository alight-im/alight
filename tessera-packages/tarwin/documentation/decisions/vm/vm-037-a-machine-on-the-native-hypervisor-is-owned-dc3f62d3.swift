import DocKit

/// DocKit conversion of `VM-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-037 — A machine on the native hypervisor is owned by TvmmNativeMachine (tvmm/Sources/TVMM/NativeMachine.swift).", path: "tarwin/decisions/vm/vm-037-a-machine-on-the-native-hypervisor-is-owned-dc3f62d3")
enum DecisionVM037AMachineOnTheNativeHypervisorDC3F62D3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A machine on the native hypervisor is owned by `TvmmNativeMachine` (`tvmm/Sources/TVMM/NativeMachine.swift`). Each vCPU is made and run by its own thread (`makeCpu`, `runCpu`); the runtime, device models and stopped-vCPU registers are touched only on the machine lane, a monitor the embedder supplies (`TvmmMachineLane`: `serialized`, `sleep`, `wakeAll`), because the TVMM library has no thread or lock primitives. CPUs past the topology's boot set are installed in the runtime as present and powered off; their threads sleep on the lane until the guest powers them on (`TvmmNativeCpu.poweredOn`). An idle guest's thread sleeps in the kernel (HV-023), so the loop re-enters after a wait exit. The first shutdown, reset, fault, failed `run` or `stop()` is the machine's end: it is recorded on the lane, lane sleepers are woken and `requestExit` is sent to every other vCPU, and every `runCpu` returns that same end.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §23.3 ties a vCPU to its creator thread, so a per-vCPU thread is the only shape; one lane keeps device models single-threaded without a lock per device. The end is checked on the lane before every entry and `requestExit` latches in the kernel, so a stop can neither be missed by a thread between service and entry nor leave one asleep. Waking lane sleepers from the power-on itself, not on every exit, keeps an exit's cost independent of the number of powered-off CPUs (benchmark `exitCostDoesNotGrowWithTheNumberOfSleepingCpus`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1902, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
