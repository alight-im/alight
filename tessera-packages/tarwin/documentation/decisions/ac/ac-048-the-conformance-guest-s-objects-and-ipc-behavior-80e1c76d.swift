import DocKit

/// DocKit conversion of `AC-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-048 — The conformance guest's Objects and IPC behavior cases (objects.handle-lifetime…", path: "tarwin/decisions/ac/ac-048-the-conformance-guest-s-objects-and-ipc-behavior-80e1c76d")
enum DecisionAC048TheConformanceGuestSObjectsAnd80E1C76D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest's Objects and IPC behavior cases (`objects.handle-lifetime`, `ipc.channel`, `ipc.port`, `ipc.ring`, `ipc.call`, `ipc.cancel`, `ipc.peer-death`), its eight finite Scheduling cases its Probes cases (`probes.verifier-positive`, `probes.verifier-negative`, `probes.hooks`, `probes.maps-and-rings`, `probes.helper-isolation`, `probes.overhead` and the eight `probes.hook.*` cases), its Devices cases (`device.dma-isolation`, `device.interrupts`, `device.restart-under-load`, `device.hotplug-removal`, `device.kmetal-paravirtual-gpu`), its GPU cases (`gpu.memory-charging`, `gpu.device-local-aperture`, `gpu.fences`, `gpu.doorbell-revocation`, `gpu.address-spaces`, `gpu.user-mode-queues`, `gpu.presentation-deadline`, `gpu.device-interface`) and its Power policy cases (`power.wake`, `power.thermal`) use the strict collection-bound behavior-health shape of AC-047: headers `tarwin-object-ipc-health`, `tarwin-scheduling-health`, `tarwin-probe-health`, `tarwin-device-health`, `tarwin-gpu-health` and `tarwin-power-health` v1, the binding rows, exactly one `object-ipc-behavior`, `scheduling-behavior`, `probe-behavior`, `device-behavior`, `gpu-behavior` or `power-behavior` row naming the case's one behavior, the exact terminator, then raw observations. Completion is evidenced by the case itself reaching the explicit end of its finite observation sequence (`completeSegment`), never by the body merely returning; the sealed definitions name each (key, behavior) pair so the controller requires exactly one row per case and a pass only for `completed-passed`. The shared emission lives in one guest helper and one host checker so no suite-specific spelling drift can make a valid target capture unverifiable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Cases whose bodies write observations straight into the capture are wrapped with their output held aside, so the health rows still precede every byte of raw output; completion is the body's own explicit completion record at the end of its finite sequence, never mere return. The `power.10000-cycles` case keeps its own strict cycle evidence, and the hypervisor suite keeps its per-key catalog, neither weakened. Section 34.1 lists the Objects, IPC, Scheduling, Probes, Devices, GPU and Power behaviors but, as with Storage, does not define a laboratory encoding for completion of a finite observation sequence. Reusing the one strict shape keeps the behavior vocabulary uniform across suites while making an early return, a partial transcript or a result row no substitute for executing the whole required behavior on target.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2923, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
