import DocKit

/// DocKit conversion of `AA-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-018 — PSCI secondary CPU entry uses x0 as the physical address of a 32-byte-aligned, 32-byte…", path: "tarwin/decisions/aa/aa-018-psci-secondary-cpu-entry-uses-x0-as-the-d642d5cb")
enum DecisionAA018PsciSecondaryCpuEntryUsesX0D642D5CB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PSCI secondary CPU entry uses x0 as the physical address of a 32-byte-aligned, 32-byte handoff block: offset 0 is the nonzero 16-byte-aligned physical kernel stack top, offset 8 is an opaque composition context, and offsets 16 and 24 must be zero. The architecture shim validates the scalar shape, enters `tarwin_kernel_secondary_bootstrap` with x0=context, x1=raw MPIDR_EL1 and x2=handoff, and leaves memory ownership, stack topology, CPU lifetime and security-key material to composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires PSCI CPU_ON startup but does not define how an entry stack and identity reach the new CPU. A fixed physical handoff is decodable before the MMU or Swift object lifetime exists; passing raw MPIDR avoids inventing an affinity compression before topology admission, and zero reserved words leave a versioned extension boundary without silently accepting malformed memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1478, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
