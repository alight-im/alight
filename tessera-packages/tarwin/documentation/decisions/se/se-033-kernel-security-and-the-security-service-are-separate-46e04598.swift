import DocKit

/// DocKit conversion of `SE-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-033 — Kernel security and the security service are separate Swift targets in tarwin-security…", path: "tarwin/decisions/se/se-033-kernel-security-and-the-security-service-are-separate-46e04598")
enum DecisionSE033KernelSecurityAndTheSecurityService46E04598 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel security and the security service are separate Swift targets in `tarwin-security`: `TarwinSecurity` contains only fixed-storage kernel policy, cryptography, keys, hardening, revocation-wire and copy/page-table enforcement boundaries, while variable-length attestation statements and TPM quote evidence live in `TarwinSecurityService`. Boot CPU feature and hardening inventories enter the kernel boundary as caller-pinned unsafe buffers, never Swift arrays.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.6 puts attestation production in the security service while §§8.2 and 25 make the kernel security decisions allocation-free. Moving the service evidence target out of the kernel module lets the central Embedded Swift gate compile every kernel-resident security file without weakening the service boundary or pretending that its variable-length arrays are kernel storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1463, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
