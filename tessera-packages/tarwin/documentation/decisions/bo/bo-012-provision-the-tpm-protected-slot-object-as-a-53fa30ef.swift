import DocKit

/// DocKit conversion of `BO-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-012 — Provision the TPM protected-slot object as a platform-created ordinary SHA-256 NV index…", path: "tarwin/decisions/bo/bo-012-provision-the-tpm-protected-slot-object-as-a-53fa30ef")
enum DecisionBO012ProvisionTheTpmProtectedSlotObject53FA30EF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Provision the TPM protected-slot object as a platform-created ordinary SHA-256 NV index of exactly 16 bytes with an empty policy and attributes AUTHWRITE, WRITEALL, AUTHREAD, NO_DA and WRITTEN after initialization (`0x62041004`); ORDERLY and both lock bits remain clear. tarboot pins the index and public-area Name, uses the index authValue in password sessions for both read and write, validates exact replies, clears the command buffer, and treats any uncertain write as possibly committed until a fresh readback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.5 requires a protected firmware variable or SoC equivalent but not a TPM encoding. A pinned ordinary index with WRITEALL carries the complete slot object in one synchronous command, NO_DA keeps recovery available after authorization failures, and exact public-area validation prevents substitution by another NV object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 274, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
