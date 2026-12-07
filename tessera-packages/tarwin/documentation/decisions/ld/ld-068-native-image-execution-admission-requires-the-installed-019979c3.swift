import DocKit

/// DocKit conversion of `LD-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-068 — Native-image execution admission requires the installed revocation list as explicit…", path: "tarwin/decisions/ld/ld-068-native-image-execution-admission-requires-the-installed-019979c3")
enum DecisionLD068NativeImageExecutionAdmissionRequiresThe019979C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Native-image execution admission requires the installed revocation list as explicit input and rejects the candidate when note 1's exact 32-byte build identifier is listed. Certificate-chain validation exposes each parsed certificate serial through a fail-closed admission hook; malformed serial evidence rejects before cryptographic verification.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.3 says revocation lists ship with every train and are enforced at load, but does not name the loader API boundary. Making the list mandatory input prevents an accidental no-revocation admission path, and checking the build identifier after structural preflight but before signer acceptance is the narrow point where its identity has been validated but execution has not been granted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1048, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
