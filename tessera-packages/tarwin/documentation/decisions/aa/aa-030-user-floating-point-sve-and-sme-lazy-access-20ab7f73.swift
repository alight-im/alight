import DocKit

/// DocKit conversion of `AA-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-030 — User floating-point, SVE and SME lazy access is controlled through CPACR_EL1, never…", path: "tarwin/decisions/aa/aa-030-user-floating-point-sve-and-sme-lazy-access-20ab7f73")
enum DecisionAA030UserFloatingPointSveAndSme20AB7F73 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User floating-point, SVE and SME lazy access is controlled through CPACR_EL1, never CPTR_EL2, in Tarwin's VHE host regime. Each unit is represented by its exact dependent two-bit pair (FPEN bits 21:20, ZEN bits 17:16, SMEN bits 25:24); publication preserves every unrelated CPACR bit and rejects a partial pair rather than normalizing it. Ordinary FP/SIMD is enabled for the initial user thread because §12.10 saves it eagerly, while SVE and SME are inserted into the per-thread mask only after their first-use trap.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 requires lazy SVE/SME enablement and migration of the units a thread has used, but does not name the VHE control boundary. CPTR_EL2 controls EL2 execution and substituting it would either fail to trap user first use or perturb kernel execution; CPACR_EL1 is the architected lower-exception-level control. Treating each dependent EL1/EL0 encoding as one pair avoids a state in which EL0EN is set but ineffective, and fail-closed partial decoding prevents unknown firmware or composition state from becoming accidental user authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1490, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
