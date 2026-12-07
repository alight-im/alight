import DocKit

/// DocKit conversion of `SE-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-085 — Kernel-runtime measurements on a DICE machine are committed by…", path: "tarwin/decisions/se/se-085-kernel-runtime-measurements-on-a-dice-machine-are-eebcc8b7")
enum DecisionSE085KernelRuntimeMeasurementsOnADiceEEBCC8B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-runtime measurements on a DICE machine are committed by `tarwin-security/attest/Sources/TarwinAttest/DiceMeasurementBackend.swift` as one domain-separated secure-element derivation before the matching TCG event is appended. The derivation input is exactly the 32-byte domain string `Tarwin DICE kernel measurement 1`, the one-byte PCR number and the 32-byte event digest, so runtime measurements cannot collide with tarboot's boot composite, a developer-mode statement or another PCR. The backend proves derivation unlocked and countable before use, derives first because `recordMeasurement` documents the secure element as already containing the measurement, then appends the same PCR/digest/event triple and proves the public chain advanced exactly once to `SHA-256(previous chain || SHA-256(input))`. A false derivation result is uncertain under the mailbox contract, so it stops the measurement log; after the derivation may have been accepted, a log or state proof failure is terminal `measurementFailed` through the existing attestation-state transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.4 says the kernel extends PCRs 10 through 12 and says DICE platforms derive compound device identifiers from measurements, but it does not fix the canonical runtime derivation input or the proof ordering. Encoding the PCR and a runtime-only domain prevents the same event digest from representing two different measurements while keeping the TCG log's PCR numbering for one verifier format. Public-chain recomputation is the DICE analogue of TPM readback: it checks the evidence a verifier receives rather than merely trusting a nonzero mailbox completion. Tests: `DiceMeasurementBackendTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 147, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
