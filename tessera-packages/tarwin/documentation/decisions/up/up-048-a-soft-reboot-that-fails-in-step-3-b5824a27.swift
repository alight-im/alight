import DocKit

/// DocKit conversion of `UP-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-048 — A soft reboot that fails in step 3 after it stopped something, and before the jump…", path: "tarwin/decisions/up/up-048-a-soft-reboot-that-fails-in-step-3-b5824a27")
enum DecisionUP048ASoftRebootThatFailsInB5824A27 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A soft reboot that fails in step 3 after it stopped something, and before the jump, undoes step 3 before it asks for the reboot through firmware (§29.3; this closes what UP-041 and UP-044 left to the caller). `softReboot` calls the platform, in the reverse of the order it stopped things: `releaseSecondaryCPUs`, `unmaskInterrupts`, `resumeProcesses`, `resumeDevices`, then `unloadBootSet`. Devices come last because the DeviceKit manager is a process and can run them only once it runs itself; they are asked even when a process stays stopped, so that as much as can runs. A quiesce that fails has stopped nothing else, so only `resumeDevices` is called. When processes and devices run again the outcome is `fullRebootRequired`; when one stays stopped it is the new `resetRequired`, which tells the caller that a shutdown in order cannot complete and the machine is reset as it stands. `SoftRebootDeviceKit.resumeDevices` (the former `restoreDevices`) keeps the finished restart transition after a full quiesce and asks the DeviceKit manager to resume each device with reason `restart`, a device before every device that depends on it (the reverse of the stop order); a device that does not answer leaves it and its dependents stopped and is asked again by the next call; the step then ends `resumed` and can quiesce again. `SoftRebootJobStop` is generic over the scheduler's `SoftRebootThreadRelease` and its `resumeProcesses` thaws the root job through it. `HostedSoftRebootPlatform` keeps the interrupt state the first mask found and restores it, and releases the CPUs it parked. A failure in the measurement or in the slot selection, before step 3, also frees the reserved memory the boot set was loaded into.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.3 says only that a full reboot through firmware replaces a soft reboot that cannot be made; a reboot through firmware is a shutdown (§26.3), which needs processes to run their termination, the DeviceKit manager to stop devices in order and interrupts to be delivered. Handing over with devices quiesced, processes stopped and interrupts masked left the caller to rebuild an order only the sequence knows, and a caller that forgot one step hung the shutdown. The reverse order is the only one in which each thing resumed finds what it needs already running. A separate outcome for an undo that did not complete keeps `fullRebootRequired` meaning one thing: the system runs and can shut down.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2134, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
