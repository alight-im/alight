import DocKit

/// DocKit conversion of `AA-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-037 — Local aarch64 GIC CPU-interface initialization is one fail-closed privileged primitive…", path: "tarwin/decisions/aa/aa-037-local-aarch64-gic-cpu-interface-initialization-is-one-19b74075")
enum DecisionAA037LocalAarch64GicCpuInterfaceInitialization19B74075 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Local aarch64 GIC CPU-interface initialization is one fail-closed privileged primitive: enable and read back ICC_SRE_EL2 bit zero, require the architecturally valid four-to-eight-bit ICC_CTLR priority-width encoding, reject a noncanonical interrupts-on PMR byte, select separate EOIR/DIR mode with read-back proof while clearing programmable firmware control leftovers such as CBPR, clear only the active-priority registers meaningful for that width (AP1R0 for four/five bits, AP1R1 added at six, AP1R2/AP1R3 added at seven/eight), publish a zero group-one binary point and the policy PMR, enable Group 1, and verify Group 1 and PMR read-back. Failure is terminal unsupported-hardware evidence, never a partially trusted controller. Redistributor, distributor, LPI-table and ITS programming remain separate composition phases.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.1 makes GICv3 mandatory and section 18.2 relies on explicit acknowledge/mask/complete behavior, but neither defines local CPU-interface initialization or warm-reset active-priority handling. Read-back proof is necessary because SRE or control writes can be disabled by firmware; inherited active priorities otherwise form an invisible preemption ceiling after firmware use or soft reboot. Width-exact AP register access avoids undefined accesses on narrower implementations, while keeping MMIO phases separate preserves the architecture layer boundary and the composition's mapping ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1504, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
