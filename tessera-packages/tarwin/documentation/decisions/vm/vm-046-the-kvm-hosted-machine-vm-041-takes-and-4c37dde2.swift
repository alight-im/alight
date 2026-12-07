import DocKit

/// DocKit conversion of `VM-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-046 — The KVM-hosted machine (VM-041) takes and starts from §24.4 snapshots.", path: "tarwin/decisions/vm/vm-046-the-kvm-hosted-machine-vm-041-takes-and-4c37dde2")
enum DecisionVM046TheKvmHostedMachineVm0414C37DDE2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The KVM-hosted machine (VM-041) takes and starts from §24.4 snapshots. `HostMachineControl.snapshot(identifier:parent:stopping:to:)` holds the machine stopped through `TvmmNativeMachine.withStoppedCpus`: every vCPU is asked to exit, each vCPU's own thread services whatever exit was already on its way, re-enters once so the kernel completes what that exit was owed (the entry is ended by the latched exit request before any guest code runs), and then, settled, gives its record on the thread that owns it; powered-off vCPUs answer without entering. With all answers in and nothing else on the machine lane, the store of VM-044 captures RAM, the vCPU records and one record per occupied PCI slot, and the vCPUs run on (or, with `stopping`, the machine ends there as stopped). A vCPU record (`TvmmNativeCpu.stoppedState`, x64 only) is a version byte, the powered-on flag and register sets 3, 0, 1, 5, 6, 4 of HV-028 in the order a restore writes them. A virtio function's record (`VirtioPCIFunction.stoppedState`, `tvmm/Sources/TVMM/StoppedState.swift`) is its command register, BAR, ISR, the guest-writable configuration bytes, the MSI-X table with mask and pending bits, the virtio common configuration with every queue's layout, and the device model's own block (bus mastering and, per pinned queue, the available and used positions and whether it is broken); the console and block models give one, a model that does not makes the snapshot fail rather than be partial. No request is in flight in a record because the models complete each request inside the notification that made it. Restore validates a record as data from outside: only states a driver could have reached are accepted (status values, features within the offer, queue sizes, rings inside RAM, vectors in range, no deliverable vector left pending), and a refused record leaves the function as it was and its model reset; a vCPU whose record was refused does not run. A restoring machine is built as for boot, the store verifies the snapshot before the machine is touched, each vCPU's state is installed by its own thread, and no vCPU enters the guest until all have theirs. An incremental snapshot's dirty set is the union of the hypervisor's dirty log (guest writes, read and restarted at every snapshot) and a bitmap the VMM keeps of its own writes to guest RAM (`GuestRam`, device-model completions and used rings, which no stage-two log sees); `parent` must be the last snapshot this control took of this machine. A restored vCPU's time-stamp counter continues from its captured value and the paravirtual clock from the same origin, so a restored guest's time does not include the time it spent stored. `tvmm run --snapshots <dir>` takes a snapshot at each SIGUSR2 (a dedicated thread waits for the signal, blocked everywhere else), numbered one past the directory's highest, incremental where the file system clones and full otherwise; `--restore <id>` starts from one. The KVM gate offers the guest only the paravirtual features whose state the register sets carry (clock, stable clock, steal time). The disks are not part of a snapshot: they must be as they were when it was taken.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §24.4 requires snapshots of complete machine state and restore, and VM-044 left the store without a machine that feeds it. Settling by re-entry is the only way to bring a vCPU that stopped at an MMIO or port exit to a state the register sets describe without the VMM knowing each hypervisor's partial-instruction state. Records are per function and validated because a snapshot file is input, and a half-restored transport would hand a guest's memory to a device model under the wrong layout. The VMM's own writes must be tracked because a device model's write to a page the guest did not touch would otherwise be missing from an increment and the restored guest would read stale device data. Disk contents are the volume's concern (a TRFS clone taken with the snapshot), which the hosted backend's plain files do not offer; it is stated rather than imitated by copying. Proven with Linux guests of one and four processors computing and writing their disk while snapshotted, restored from a full and from an incremental snapshot (`linuxGuestSnapshotRestoresIntoANewMachineThatCarriesOn`, `linuxGuestAtWorkIsSnapshottedIncrementallyAndEachSnapshotRestores`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1911, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
