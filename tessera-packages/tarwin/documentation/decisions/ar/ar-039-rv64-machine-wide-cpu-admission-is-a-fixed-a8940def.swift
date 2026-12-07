import DocKit

/// DocKit conversion of `AR-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-039 — rv64 machine-wide CPU admission is a fixed-storage accumulator over validated hart discovery snapshots.", path: "tarwin/decisions/ar/ar-039-rv64-machine-wide-cpu-admission-is-a-fixed-a8940def")
enum DecisionAR039Rv64MachineWideCpuAdmissionIsA8940DEF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 machine-wide CPU admission is a fixed-storage accumulator over validated hart discovery snapshots. Every inserted hart must satisfy the complete mandatory closure; Sv57, Smmtt, Zkr entropy, the complete rv64.zvk closure and Svvptc are intersected across online harts before use. `vlenb` is not an optional feature to intersect by presence: one nonzero power-of-two value must be identical on every hart, and any invalid or heterogeneous length makes the machine unsupported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 makes features machine-wide and section 12.10 makes RVV eager thread state, but neither says how SMP evidence is combined. Presence intersection is sufficient for optional facilities, while vector length is part of the machine-context representation and cannot degrade to a minimum or per-thread width without corrupting migration; uniformity is therefore admission evidence rather than a scheduler exception.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1688, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
