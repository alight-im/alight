import DocKit

/// DocKit conversion of `IP-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-017 — Continuous ring polling is a kernel-internal PortObject.pollRing turn over the live…", path: "tarwin/decisions/ip/ip-017-continuous-ring-polling-is-a-kernel-internal-portobject-e0060dc9")
enum DecisionIP017ContinuousRingPollingIsAKernelE0060DC9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Continuous ring polling is a kernel-internal `PortObject.pollRing` turn over the live port object and ring-owner process, not a `Port.enter` call and not a handle-authorized operation. Composition invokes it only after the Power resource's policy has granted the owner a dedicated polling CPU. The turn uses an infinite deadline, never enrolls or parks a waiter, and reports `.wouldSleep` as ring idleness; a closed port, ownership mismatch and a missing ring remain InvalidHandle, AccessDenied and Unsupported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.5 requires continuous consumption for dedicated polling CPUs but does not define the boundary between that power/scheduler policy and IPC. Polling through the syscall path would wrongly require a user handle and could sleep; polling through the object reference preserves the ring owner's process authority for submitted handle operations while leaving admission to the Power-policy composer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1394, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
