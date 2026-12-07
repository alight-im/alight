import DocKit

/// DocKit conversion of `AX-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-004 — x64 fixed physical edge IPIs write vector, fixed delivery mode and the full x2APIC…", path: "tarwin/decisions/ax/ax-004-x64-fixed-physical-edge-ipis-write-vector-fixed-5155f73e")
enum DecisionAX004X64FixedPhysicalEdgeIpisWrite5155F73E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 fixed physical edge IPIs write vector, fixed delivery mode and the full x2APIC destination in one 64-bit interrupt-command MSR with the level bit clear. Tarwin uses explicit per-CPU destinations for stop/reschedule operations rather than broadcast shorthand, and SIPI encoding treats its vector field as a nonzero startup-frame number rather than an IDT vector.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin requires x2APIC but does not define the CPU-control command shape. The x2APIC command is one architectural MSR, fixed edge delivery has no INIT assert semantics, and explicit destinations make CPU stopping evidence exact rather than depending on broadcast completion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1316, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
