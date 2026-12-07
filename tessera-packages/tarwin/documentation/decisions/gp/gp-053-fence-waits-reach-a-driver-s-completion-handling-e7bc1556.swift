import DocKit

/// DocKit conversion of `GP-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-053 — Fence waits reach a driver's completion handling threads (section 22.4) through…", path: "tarwin/decisions/gp/gp-053-fence-waits-reach-a-driver-s-completion-handling-e7bc1556")
enum DecisionGP053FenceWaitsReachADriverSE7BC1556 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Fence waits reach a driver's completion handling threads (section 22.4) through `TarwinGPUDonation` (`tarwin-gpu/gpu-donation`). The priority a fence reports is the waiter's scheduling class (`SchedClass`); a wait lends at most the interactive class, nothing for an idle waiter, and never lowers a thread. Completion threads are registered per device, keyed by the IOMMU group of the slot's lease: a thread of the process holding the slot registers itself with `KernelGpuFenceContext.setCompletionThread(slot:register:)` (the slot handle needs `Manage`; registering needs a live lease, stopping does not), a thread handles one device's completions (a second device answers Busy), and a device has at most eight such threads (one more answers OutOfMemory). A registered thread runs at least at its floor: the highest class lent by any fence made for its device. The floor is not written to the scheduler beside the wait graph; `FenceDonation.lending(_:)` presents it to `WaitDonation` as the thread's own class and re-settles the thread with `classChanged`, so the scheduler sees one inherited class per thread, a completion thread waiting for a lock lends its floor to the holder, and a handover keeps it. `FenceMachine.donate` gained the fence's pool index and `FenceCallMachine.donate` the group, recorded per fence at creation, so the kernel finds the device without a lookup under the fence's lock. `FenceDonation.removeGroup` ends a torn-down group's registrations and `removeWorker` an exiting thread's. A table too small for a donation counts it in `dropped` and lends nothing. Lock class 32 (`LockClass.fenceDonation`) is the table's gate, a leaf inside the wait-donation graph's lock (23); classes 32 to 39 are the GPU packages'.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.4 says fence waits propagate the waiter's QoS to the driver's completion handling threads and names neither how a thread becomes one, what QoS means for a deadline waiter, nor how the boost meets priority inheritance. Two writers of a thread's inherited class would overwrite each other (the scheduler holds one), and a boost that stopped at the completion thread would be inverted by any lock that thread takes, which section 12.2 rule 3 forbids. Per-device registration keeps a wait on one device from raising another device's threads in a driver process that serves several. The interactive cap is EX-150's: a deadline reservation is not lent through a wait. Eight threads bound the work done under a fence's lock when a floor moves. Self-registration needs no thread handle and cannot name a thread of another process.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2548, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
