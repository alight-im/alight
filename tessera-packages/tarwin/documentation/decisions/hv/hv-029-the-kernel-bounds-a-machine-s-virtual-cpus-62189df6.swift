import DocKit

/// DocKit conversion of `HV-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-029 — The kernel bounds a machine's virtual CPUs at 512 (§32, \"Virtual CPUs per machine\") and…", path: "tarwin/decisions/hv/hv-029-the-kernel-bounds-a-machine-s-virtual-cpus-62189df6")
enum DecisionHV029TheKernelBoundsAMachineS62189DF6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel bounds a machine's virtual CPUs at 512 (§32, "Virtual CPUs per machine") and not by the host's processor count. `admitVcpu` (`tarwin-hv/Sources/TarwinHV/Guest.swift`) used to refuse a virtual CPU once the machine had as many as the host has processors; §23 and §32 state no such bound, a virtual CPU is "run by the thread that created it" (§23.2) and so shares processors as threads do, and §23.8's density target presumes more virtual CPUs than processors. "Up to the host's count" (§24.2) is a rule of tvmm's configuration, which it applies itself. The function takes no host count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §23.2, §32
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1579, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
