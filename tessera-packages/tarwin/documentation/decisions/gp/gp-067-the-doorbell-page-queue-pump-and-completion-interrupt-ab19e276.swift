import DocKit

/// DocKit conversion of `GP-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-067 — The doorbell page, queue pump and completion interrupt of one tessera.tvgpu lane are…", path: "tarwin/decisions/gp/gp-067-the-doorbell-page-queue-pump-and-completion-interrupt-ab19e276")
enum DecisionGP067TheDoorbellPageQueuePumpAndAB19E276 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The doorbell page, queue pump and completion interrupt of one `tessera.tvgpu` lane are one serialized device-service object, `TvGpuDeviceServiceLane` (`drivers/tvgpu/Sources/TvGpuGuest/DeviceService.swift`), rather than three pieces a host may compose in another order. Its construction accepts only a doorbell page and software lane carrying the same immutable client/context/device/epoch and ring-geometry negotiation. Every access exit reaches `accessDoorbell`: a valid edge is consumed only as a hint and ring positions remain authoritative; a load or fetch faults without state change; any other store closes the page and revokes the lane as `protocolViolation`, reported as transport corruption rather than reset or removal. One `service` pass drains retained completions first, consumes at most one command when the lane is free, then publishes that command's rendered completion because the portable software backend executes synchronously. Compositor release publication goes through the object's bound interrupt hook, `revoke` stops doorbell notification before giving an accepted but uncompleted frame exact failure ownership, and the object is in the package's object-only Embedded Swift check with a scale benchmark for an empty service pass.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay makes a wrong doorbell store close and quarantine the lane but did not name the object that joins that rule to the queue pump and interrupt ordering. A composite object is necessary because separately composed pieces could observe a violation yet continue consuming commands, or ring the interrupt before release publication.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2705, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
