import DocKit

/// DocKit conversion of `GP-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-045 — A tessera.tvgpu queue pair has one doorbell page that is never backed by memory.", path: "tarwin/decisions/gp/gp-045-a-tessera-tvgpu-queue-pair-has-one-doorbell-2c16e2a1")
enum DecisionGP045ATesseraTvgpuQueuePairHas2C16E2A1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A `tessera.tvgpu` queue pair has one doorbell page that is never backed by memory. The device model takes every access: one naturally aligned 32-bit store at offset zero is the notification edge and its value is ignored; any other store is a violation that faults, quarantines the lane and closes the page; every load and fetch faults with no data and no state change. Edges coalesce. Stopping the page (queue teardown step one, slot revocation) makes every later access fault and discards an unconsumed edge. The contract is the `trappedDoorbell` capability bit and is part of the profile-1 baseline: a device without it negotiates no user-mode lane.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Under GP-044 a guest kernel can grant the paravirtual doorbell only if something beneath it faults loads, and the paravirtual device is where that can be guaranteed; without it Ember on the paravirtual GPU would have no grantable doorbell on any instruction set. MosaicDisplay left the doorbell's layout and read behaviour open. Ignoring the stored value keeps the page from becoming a data channel beside the rings; making the bit baseline keeps a device from silently offering a readable doorbell.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2365, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
