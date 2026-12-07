import DocKit

/// DocKit conversion of `PW-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-080 — The kernel-profile owner of WakeLock objects and of the power calls is the nested…", path: "tarwin/decisions/pw/pw-080-the-kernel-profile-owner-of-wakelock-objects-and-ce760a0b")
enum DecisionPW080TheKernelProfileOwnerOfWakelockCE760A0B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel-profile owner of WakeLock objects and of the power calls is the nested package `tarwin-power/power-kernel` (`TarwinPowerKernel`): `KernelPowerSpace` holds the wake-lock table, the wake alarms and a fixed pool of WakeLock objects under one power lock, and `KernelPowerContext` is the `PowerCallContext` the `PowerCalls` provider runs over. What only the composition has comes through `PowerCallMachine`: the ports by koid, the Boot clock, the entitlement answer, front-most and audio-output, the audit record, the resume of a process and the next deadline.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `tarwin-power` is below the call context's packages, so the join cannot live in it; the other subsystems' object owners have the same shape (`tarwin-ipc/kernel`, `tarwin-device/kernel`, `tarwin-gpu/gpu-kernel`). The folder is not `kernel` because SwiftPM names a local package by its folder and those are linked into the same image. `PowerCallBridge` stays for hosts that own their state in one value; the kernel needs the lock, the pool and the deferred close it has no place for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1864, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
