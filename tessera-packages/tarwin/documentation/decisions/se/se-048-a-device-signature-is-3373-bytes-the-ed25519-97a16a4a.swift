import DocKit

/// DocKit conversion of `SE-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-048 — A device signature is 3373 bytes: the Ed25519 signature (64) followed by the ML-DSA-65…", path: "tarwin/decisions/se/se-048-a-device-signature-is-3373-bytes-the-ed25519-97a16a4a")
enum DecisionSE048ADeviceSignatureIs3373Bytes97A16A4A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A device signature is 3373 bytes: the Ed25519 signature (64) followed by the ML-DSA-65 signature (3309, empty context) over the same message, and the device's public signing identity is the Ed25519 key (32) followed by the ML-DSA-65 key (1952). `KernelKeyring.signAsDevice` makes it from a `signing` and a `postQuantumSigning` key and leaves zeros when either half cannot sign; `deviceSignatureValid` accepts it only when both halves verify. This is the signature `SealedCodeObject.seal` checks over the SE-043 transcript.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 makes all signatures hybrid and has the device key sign what the device finalizes, but the image envelope of section 7.1 note 2 carries certificate chains a device-local signature has no use for: the verifier is the same kernel that holds the key. A fixed concatenation needs no parser. Both halves sign the message itself, as the loader's hybrid check does, so neither can be stripped or replaced independently.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2385, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
