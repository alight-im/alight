import DocKit

/// DocKit conversion of `BO-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-013 — On DICE platforms derive the next CDI as HMAC-SHA256 keyed by the current CDI over the…", path: "tarwin/decisions/bo/bo-013-on-dice-platforms-derive-the-next-cdi-as-5a965e48")
enum DecisionBO013OnDicePlatformsDeriveTheNext5A965E48 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On DICE platforms derive the next CDI as HMAC-SHA256 keyed by the current CDI over the fixed bytes `Tarwin DICE CDI 1` followed by the exact 32-byte boot-set measurement and then the exact 32-byte boot-configuration measurement. Erase padded key blocks and intermediate digests before returning.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.4 requires derivation from the same measurements but does not fix their encoding or MAC. The fixed order and domain separator make the input unambiguous without allocation or re-encoding, while HMAC-SHA256 matches the SHA-256 measurement bank required by the QEMU boot profile.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 275, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
