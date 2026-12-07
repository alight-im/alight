import DocKit

/// DocKit conversion of `BO-141` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-141 — aarch64 and rv64 startup have transport-specific composition drives that consume their…", path: "tarwin/decisions/bo/bo-141-aarch64-and-rv64-startup-have-transport-specific-ae04168e")
enum DecisionBO141Aarch64AndRv64StartupHaveTransportAE04168E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 and rv64 startup have transport-specific composition drives that consume their admitted mechanism artifacts rather than trusting an issue closure. `driveAArch64PSCIStartup` and `driveRV64SBIHartStartup` have no issue-closure parameter: the composition constructs exactly one validated CPU_ON monitor call or HSM `hart_start` ECALL per request through the architecture transaction. The entry point and context remain caller evidence because they name kernel memory the boot composition does not own; unlike x64 there is no trampoline artifact because both architectures enter the secondary directly at the physical entry. A validated controller of the wrong machine family or transport is the shared pre-machine `startupTransportMismatch` case. Ordering, inventory identity, mechanism and overlap refusals consume nothing; consumption occurs before the first machine-visible doorbell and is never reset after an architecture transaction failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-140 closed the x64 substitution hole inside the composition; leaving aarch64 and rv64 on raw issue closures would still let a caller admit one mechanism artifact and doorbell through another closure. Making the production composition construct the architectural call keeps mechanism authority, ordering evidence and the one drive attempt in one owner. The raw drive remains for non-production transport experiments, not the production composition path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 69, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
