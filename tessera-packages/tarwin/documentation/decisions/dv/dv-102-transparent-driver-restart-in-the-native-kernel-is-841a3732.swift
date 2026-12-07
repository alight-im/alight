import DocKit

/// DocKit conversion of `DV-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-102 — Transparent driver restart in the native kernel is KernelDeviceRestarts…", path: "tarwin/decisions/dv/dv-102-transparent-driver-restart-in-the-native-kernel-is-841a3732")
enum DecisionDV102TransparentDriverRestartInTheNative841A3732 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transparent driver restart in the native kernel is `KernelDeviceRestarts` (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceRestarts.swift`): one `DeviceRestartCoordinator` per leased group in caller-pinned records, indexed by group and by node, under one leaf lock taken inside the device lock. A lease is admitted from the new `DeviceCallMachine.slotCreated(lease:koid:)` (default: nothing). The composition's group teardown is wrapped in `RestartTeardown`, so the registry still sequences the revocation and the coordinator runs one step per registry step (`begin` and `advanceStop` gained `through:`); the data paths keep their requests inside the first step, before interrupts are masked. The next lease of the group with a newer epoch is the replacement: its admission runs replay, network resume and the stream gap, and a step that cannot finish yet is retried by `poll`. A replacement that fails before its resume finished is stopped again from `.resuming` and the downtime is still counted from the first failure. A lease that proves an unseen teardown (newer epoch while the record is running) keeps the requests then and resumes. The cause is `.terminated` unless `fail(group:failure:)` declared `.hung` or `.dmaFault` first; a DMA fault is not downgraded by a later declaration, and its live lease is withdrawn with `KernelDeviceSpace.withdraw(koid:)`, which queues the same revocation a last close does. A full table answers `.exhausted` and that lease is torn down without restart.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.6 orders the steps but the registry (section 19.2) already owns the revocation order and its retries, and two sequencers over the same hardware steps could disagree. Letting the registry drive and the coordinator follow keeps one order, and puts step 2 (keep requests) ahead of step 1's first hardware effect, which is the only order in which no completion is lost. Keying on group and epoch is what the lease already proves. The spec names three causes (termination, watchdog, DMA fault); the kernel sees only the lease end, so the cause has to be declared before it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2619, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
