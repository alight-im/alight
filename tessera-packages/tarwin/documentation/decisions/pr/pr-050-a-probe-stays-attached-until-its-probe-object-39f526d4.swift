import DocKit

/// DocKit conversion of `PR-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-050 — A probe stays attached until its Probe object is destroyed: the last handle is closed…", path: "tarwin/decisions/pr/pr-050-a-probe-stays-attached-until-its-probe-object-39f526d4")
enum DecisionPR050AProbeStaysAttachedUntilIts39F526D4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A probe stays attached until its Probe object is destroyed: the last handle is closed (process exit included) and no call still holds the object. The kernel's `CallMachine.destroy` hook hands the header to `KernelProbeSpace.destroy`, which only queues it, because the hook runs under the releasing path's locks. `settle(machine:)`, called by every attach, after a handle close and from the timer tick while `pendingCount` is nonzero, detaches with no lock held: the point stops entering the image at once; while hits are still inside, the image stays sealed and the maps stay pinned and the object stays queued for the next `settle`; then the text is unsealed, the maps are unpinned and the slot is retired. `reclaim()` returns retired slots after the object space's read epoch. Probe objects, their image slots, loaded-image records and 64 map owners each come from fixed slabs given at initialization; nothing is allocated. What the machine provides is `ProbeCallMachine`: the device-key check (`probeImageStanding`, which the composition implements with `verifyProbeDeviceImageSignature`, the trust store's keys, the secure element's evidence and revocation), sealing and unsealing the text pages (W^X), pinning a memory object's pages, and the entropy for a hash map's key.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        No loadable code may outlive its authority (section 27.1), and an image must never be freed under a running hit (PR-008). Keys, page tables and the memory manager belong to other packages; the protocol is the boundary so integration is a linking exercise.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 383, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
