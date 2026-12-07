import DocKit

/// DocKit conversion of `GP-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-084 — The serialized whole-device service of one machine-hosted tessera.tvgpu is…", path: "tarwin/decisions/gp/gp-084-the-serialized-whole-device-service-of-one-machine-e09284d4")
enum DecisionGP084TheSerializedWholeDeviceServiceOfE09284D4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The serialized whole-device service of one machine-hosted `tessera.tvgpu` is `TvGpuMachineDevice` (`drivers/tvgpu/Sources/TvGpuGuest/MachineDevice.swift`): the register file's owner, the per-lane binding lifecycle and the completion-interrupt edges the hosting machine injects, over caller-owned lane slot, object, scratch and interrupt-cell storage. A lane binds when its surface registration or its first ringed command is observed — at the wire access that registered or notified and at every service pass, never lazily by the client — because the register file's serialized accesses are the ordering the first-command-before-surface rule needs: work ringed before the machine could bind it to a surface binds the terminal pre-surface lane even when a surface exists by then, while positions that are neither fresh nor canonical pre-surface evidence convict the lane as transport corruption. An access to the doorbell slot of a lane with no service object yet follows the doorbell rules itself: loads and fetches fault, the one aligned 32-bit store is only a hint, and any other store quarantines the lane. Completion interrupts are a per-lane monotonic edge counter the machine compares against what it last injected; edges coalesce exactly as the contract states, since ring positions remain authoritative. A surface retirement pauses consumption — never execution into a grant whose backing may be reused — while retained completions still flush through a second view of the same interrupt cell, and re-registration rebinds the lane only after every old-registration receipt and pixel use has drained (GP-081). `LANE_RESET` revokes the lane object inside the access that began it, exact failure ownership included; the lane returns to idle only through the machine's positive drain evidence in `teardownDrained`, which destroys the object and drops every registration. A lane revoked by its own teardown is not transport corruption and is never reported quarantined for it. Describing the device in a guest's DTSpec tree and raising the interrupts in the machine's interrupt controller remain the hosting machine's; tvmm does not compose it yet. `TvGpuMachineDeviceTests` covers wire-driven negotiation, binding, end-to-end execution with distinct compositor release, pre-surface failure without execution, doorbell violation and load faults, exact reset teardown, surface rebind and identity geometry; `TvGpuMachineDeviceScaleBenchmarkTests` repeats whole lane lifecycles and rejects cost growth.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay.md "Device interface 1" and "Interrupts" define the register file and the interrupt edge rule, and GP-080/GP-082 bind single lanes, but nothing named the serialized object that owns the register file across lane lifecycles, decides when a lane is bound or convicted, or carries the interrupt edge to the machine. One composition is necessary because separately wired pieces could quarantine a lane for its own teardown's revocation, execute a command into a retired surface before noticing the retirement, or raise interrupts for events that never release-published a receipt position. Placement-initialized lane objects in caller-owned storage keep the whole device allocation-free and inside the package's object-only Embedded Swift check, since the alternative — per-lane heap boxes — would both allocate and move values the lane contract makes noncopyable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3010, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
