import DocKit

/// DocKit conversion of `UP-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-080 — TRB1 is the fixed release-family inventory of a macOS release bundle.", path: "tarwin/decisions/up/up-080-trb1-is-the-fixed-release-family-inventory-of-c6e3ca99")
enum DecisionUP080Trb1IsTheFixedReleaseFamilyC6E3CA99 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRB1 is the fixed release-family inventory of a macOS release bundle. The bundle namespace is exactly `release/`, `release.zip`, `release.dmg` and `release.trb`; the canonical fixed-width little-endian record names the train, security version and target system root and carries three size/SHA-256 records in contract order for `release/release.trl`, `release.zip` and `release.dmg`, followed by a digest of the record itself. Bundle production derives the inventory from the same authenticated family it writes; validation parses the canonical record, checks its trailing digest and requires the named objects' sizes and digests plus the train facts to agree before accepting the family. TRB1 is transport evidence only and never replaces installation-trust validation of the signed train and recovery boot set inside `release/`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Validating the layout and both macOS transports separately proved each artifact authentic but not that they were one family, and release automation otherwise had to parse both transport formats merely to detect substitution or truncation. A small canonical inventory gives hosts exactly the family boundary while keeping trust where it belongs. Tests: end-to-end release-bundle staging/checking, substituted inventory, mixed transport family, foreign object, output-conflict and reproduction cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 14, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
