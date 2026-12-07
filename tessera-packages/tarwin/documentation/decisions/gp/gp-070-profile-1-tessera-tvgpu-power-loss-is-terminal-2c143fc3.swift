import DocKit

/// DocKit conversion of `GP-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-070 — Profile-1 tessera.tvgpu power loss is terminal for each affected lane epoch.", path: "tarwin/decisions/gp/gp-070-profile-1-tessera-tvgpu-power-loss-is-terminal-2c143fc3")
enum DecisionGP070Profile1TesseraTvgpuPowerLoss2C143FC3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Profile-1 `tessera.tvgpu` power loss is terminal for each affected lane epoch. `TvGpuDeviceServiceLane.powerDown` closes the trapped doorbell before applying lane power loss; `TvGpuSoftwareDeviceLane.powerDown` records the context-isolated transition once and uses the same exact terminal ownership rules as reset, with fault kind `powerLoss`. A valid command already release-published but not yet consumed is failed without execution, an uncompleted accepted frame is failed exactly once, and retained completion backpressure is never discarded. Recovery after power returns is composition of a fresh lane epoch by the device service, never reuse of the old ring positions or endpoint objects. The adapter-owning service records the single physical power transition in adapter-wide counters separately from each lane's context-local observation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §22.5 requires the driver to implement power management and §22.2/§22.9 forbid silently indeterminate timelines, but the profile gives no save/restore format for partially consumed user-mode queue state. Treating power loss as lane-terminal is the narrowest honest semantics: pixels already completed keep their completion evidence, while work that has not completed cannot be dropped or resurrected from stale shared-memory bytes. Closing notification first preserves the rule that doorbell edges are hints rather than evidence. A fresh epoch matches the context and recovery rules of §22.5 and §22.7 without inventing a firmware state format the paravirtual contract does not have. `TvGpuDeviceServiceTests` covers exact failure of a ringed command, doorbell closure, privacy-preserving power-loss diagnosis, recovery possibility and the lane counter.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2743, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
