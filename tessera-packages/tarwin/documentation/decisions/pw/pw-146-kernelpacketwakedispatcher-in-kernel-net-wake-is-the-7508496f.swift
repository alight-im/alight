import DocKit

/// DocKit conversion of `PW-146` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-146 — KernelPacketWakeDispatcher in kernel-net-wake is the production composition join…", path: "tarwin/decisions/pw/pw-146-kernelpacketwakedispatcher-in-kernel-net-wake-is-the-7508496f")
enum DecisionPW146KernelpacketwakedispatcherInKernelNetWakeIs7508496F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelPacketWakeDispatcher` in `kernel-net-wake` is the production composition join between `KernelWakeSourceSpace` and `PacketWakeBindingSet`. Arming enters the space’s serialized `armForSleep(token:through:)`, lends the binding dispatcher the kernel-owned registry and pinned rollback scratch, and supplies the retained packet-match closure itself: the worker tap reports the device and the closure enters `withRegistry` before `matchPacket`. Resume disarming enters `withRegistry` and uses the binding table’s armed-list routing. Interrupts, timers, hardware-matching devices and unbound patterns remain board operations supplied by the composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-143 left packet-match serialization composition-owned, but the only correct closure is the wake-source space’s own lock and registry borrow. A composition copying that arrangement can hold the wrong lock, retain the arming borrow past sleep admission, or duplicate rollback scratch with a different lifetime. This package sits above both dependencies without inverting either one: power-kernel remains independent of the network stack, while the composition-facing join makes correct serialization the direct implementation.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Keeping the match closure composition-written (rejected: every kernel duplicates the locking rule and can diverge). Making power-kernel depend on net-wake (rejected: tarwin-net is outside the kernel power layer). Passing registry and scratch as long-lived dispatcher state (rejected: they are owned by the kernel space and must be borrowed only under its serialization).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 137, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
