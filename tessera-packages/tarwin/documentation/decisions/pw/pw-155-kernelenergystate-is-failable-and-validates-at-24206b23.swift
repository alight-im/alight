import DocKit

/// DocKit conversion of `PW-155` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-155 — KernelEnergyState is failable and validates at construction that the pinned koid…", path: "tarwin/decisions/pw/pw-155-kernelenergystate-is-failable-and-validates-at-24206b23")
enum DecisionPW155KernelenergystateIsFailableAndValidatesAt24206B23 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelEnergyState` is failable and validates at construction that the pinned koid attribution table has exactly the account capacity of its pinned `EnergyLedger`. `EnergyLedger.accountCapacity` is the shared-space evidence for that check. A valid account slot can therefore never index outside attribution storage, and an oversized table cannot hide a composition that paired unrelated fixed capacities.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The ledger already refuses account slots outside its own table, but attribution was a parallel composition-owned table indexed by the same slot before writing the process koid. A short table would corrupt unrelated kernel memory before wire-facing behaviour ran, while a long one would silently accept a mismatched capacity pair. Construction-time validation is exact because fixed-capacity agreement cannot change later; scanning every open would be needless and trusting pinning alone would not prove memory safety.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 78, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
