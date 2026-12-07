import DocKit

/// DocKit conversion of `BO-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-027 — Kernel-image preparation is a proof-carrying composition whose platform reservation…", path: "tarwin/decisions/bo/bo-027-kernel-image-preparation-is-a-proof-carrying-composition-41dfae02")
enum DecisionBO027KernelImagePreparationIsAProof41DFAE02 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-image preparation is a proof-carrying composition whose platform reservation callback is invoked only after protected-path admission, complete archive/member authentication, rollback admission and boot measurement. The callback receives measured kernel geometry and must return exactly that many writable bytes plus the randomized virtual and physical bases. Exact-size reservations are required; training, target, signature-policy, ELF and relocation validation all complete inside `installMeasuredKernel` before any image byte is written. This composition still stops before memory-map finalization, firmware exit and control transfer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§6.2, 6.4 and 7.5-7.6 require authentication, measurement, random placement and relocation in that order but do not by themselves make caller discipline enforceable. Giving the allocator only measured geometry removes the otherwise possible premeasurement allocation or geometry substitution, while keeping UEFI allocation and raw-SoC placement platform-specific. Exact extent ownership is required because the handoff memory map must know which pages are kernel-private before firmware exit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 300, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
