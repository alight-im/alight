import DocKit

/// DocKit conversion of `IP-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-061 — The native kernel's synchronous calls are owned by KernelServiceSpace…", path: "tarwin/decisions/ip/ip-061-the-native-kernel-s-synchronous-calls-are-owned-d9b5aae6")
enum DecisionIP061TheNativeKernelSSynchronousCallsD9B5AAE6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's synchronous calls are owned by `KernelServiceSpace` (`tarwin-ipc/kernel`), over the channels of `KernelChannelSpace`. One spin lock covers what is machine-wide (the bindings, the directory of parked receivers by (service, CPU), a second directory of the same shape for calls running on a donated scheduling context, the blocked callers and the per-CPU work chains); the parked receivers and the donations themselves are per-CPU tables touched only by their own CPU with preemption off, because each is a token of that CPU's scheduler state. Lock order: handle tables, a channel's lock, the scheduler's propagation lock, the service space's lock, then the channel space's gate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.4 does not say how Service state is shared between CPUs. A direct switch and its reply touch one CPU's state and take one uncontended lock for the directory entries a close needs; nothing takes a lock per CPU or scans.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1791, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
