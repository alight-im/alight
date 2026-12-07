import DocKit

/// DocKit conversion of `AX-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-043 — The x64 kernel IPIs (X64KernelIPI) are x2APIC interrupt commands to one x2APIC ID…", path: "tarwin/decisions/ax/ax-043-the-x64-kernel-ipis-x64kernelipi-are-x2apic-interrupt-e4fa1744")
enum DecisionAX043TheX64KernelIpisX64kernelipiAreE4FA1744 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 kernel IPIs (`X64KernelIPI`) are x2APIC interrupt commands to one x2APIC ID: remote call and reschedule are fixed interrupts on vectors 0xFC and 0xFD, the highest priority class, below the spurious vector and above every device vector; stop is an NMI. Only stop has a broadcast form (all excluding self). Because an NMI carries no vector, the sender publishes the stop request in per-CPU state before it sends, and the NMI handler reads it there.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 names the three uses and no encoding. A stop must reach a CPU that holds an interrupt-masking lock, which on x64 only an NMI does; this is the counterpart of the aarch64 pseudo-NMI band. Broadcasting only stop keeps a panic from walking CPU topology and keeps idle CPUs asleep for other CPUs' work, as on aarch64.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1735, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
