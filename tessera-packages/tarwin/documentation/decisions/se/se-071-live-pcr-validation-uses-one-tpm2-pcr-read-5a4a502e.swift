import DocKit

/// DocKit conversion of `SE-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-071 — Live PCR validation uses one TPM2_PCR_Read whose selection is the SHA-256 bank's PCRs 8…", path: "tarwin/decisions/se/se-071-live-pcr-validation-uses-one-tpm2-pcr-read-5a4a502e")
enum DecisionSE071LivePcrValidationUsesOneTpm25A4A502E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Live PCR validation uses one TPM2_PCR_Read whose selection is the SHA-256 bank's PCRs 8 through 12 and no others. The command uses the PC Client TPM's three selection bytes; response validation accepts any `sizeofSelect` padding representation that contains those bytes, but only when PCRs 8-12 are exactly set, every other selection bit is clear, one selection entry exists, exactly five 32-byte digests follow in ascending PCR order, and the response has no trailing bytes. The update counter is carried as transaction evidence but is not part of measurement equality. `TarwinAttestService` is the hosted security-service adapter: it takes measurements and installation mode only from a ready `TarwinAttestationState`, never as independent caller parameters, builds verifier catalogs only from `MeasuredBootVerification` results, and keeps those variable-length arrays out of the embedded `TarwinAttest` target.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin sections 6.4 and 25.6 require live measurements and attestation statements but do not define the TPM read wire boundary or how the allocation-free state reaches the security service. Requiring the complete exact selection prevents a partial digest match from becoming boot evidence, while accepting zero padding avoids confusing a TPM's representation width with a different measurement. The adapter boundary keeps statement production from reintroducing caller-chosen measurements or mode bits after SE-069's verified state machine. Tests: `PCRReadValidationTests`, `MeasuredAttestationServiceTests`; benchmark: `AttestationBenchmarkTests.testPCRReadValidationCostStaysLinearInItsBoundedInput`; embedded gate: `attest/check-embedded.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2928, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
