import DocKit

/// DocKit conversion of `PR-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-046 — One dispatcher stands between the hook points and the pinned images, ProbeDispatcher…", path: "tarwin/decisions/pr/pr-046-one-dispatcher-stands-between-the-hook-points-and-f0316733")
enum DecisionPR046OneDispatcherStandsBetweenTheHookF0316733 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One dispatcher stands between the hook points and the pinned images, `ProbeDispatcher` (`TarwinProbeEntries/Dispatcher.swift`). The image word a hook point holds is the address of a `ProbeLoadedImage` the attach path's pin step builds in pinned memory beside the verified image: the entry, the text extent, the hook family and the pinned maps in manifest order; it stays until the attachment's last hit has drained, which detach already waits for. `enter(image:cpu:context:packet:)` refuses a context of another hook family, builds the hit's helper frame from that record and enters through the trampoline with the context's lanes. Beside each CPU's frame slot the dispatcher keeps the image the CPU's current hit entered, saved and restored around a hit that interrupts another; `trapResume(programCounter:cpu:)` answers the trap handler from that slot alone, so a trap is a hit's only when it lies in the text of the image that was running on that CPU. The port's `tarwin_probe_current_frame` is `currentFrame(cpu:)`. `ProbeImageExtents` and `probeTrapResume` (PR-042, PR-045) remain for a port that enters images itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27 says what a hit may do, not how the kernel gets from `ProbeAttachment.image` to the hook, maps and entry a hit needs, and every composition so far (the link tests, the native hit probe) wrote that by hand. A per-CPU slot needs no table of attached images: nothing is written at attach or detach that a trap on another CPU could read half-changed, the lookup is one comparison instead of a search, and a trap in another probe's text reached from kernel code is not mistaken for the running hit's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 379, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
