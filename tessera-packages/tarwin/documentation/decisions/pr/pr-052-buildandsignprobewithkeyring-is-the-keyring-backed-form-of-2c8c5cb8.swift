import DocKit

/// DocKit conversion of `PR-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-052 — buildAndSignProbeWithKeyring is the keyring-backed form of the compile service's signing step.", path: "tarwin/decisions/pr/pr-052-buildandsignprobewithkeyring-is-the-keyring-backed-form-of-2c8c5cb8")
enum DecisionPR052BuildandsignprobewithkeyringIsTheKeyringBackedForm2C8C5CB8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `buildAndSignProbeWithKeyring` is the keyring-backed form of the compile service's signing step. The caller names the Ed25519 and ML-DSA-65 device-key halves by keyring reference and supplies the ML-DSA random input and pinned work area; key bytes never enter the compiler. The ML-DSA context is empty because that is the context kernel probe-signature verification uses. The operation is synchronous and non-concurrent, so borrowed keyring storage and pinned cryptographic work live exactly for one compile.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires signing with the device key but PR-051 left the two operations abstract. The keyring is Tarwin's key-custody boundary, so a compile service running on a device needs this adapter rather than raw private-key bytes or a second key representation. Keeping role selection, provenance and randomness outside the adapter preserves the §25.3 trust composition: the adapter proves correct use of keyring-held keys, while the device composition decides which references are the probe-role device key.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 385, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
