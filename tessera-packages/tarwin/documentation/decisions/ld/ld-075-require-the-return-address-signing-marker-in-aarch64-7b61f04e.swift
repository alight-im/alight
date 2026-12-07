import DocKit

/// DocKit conversion of `LD-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-075 — Require the return-address-signing marker in aarch64 CIEs: for an aarch64 image, every…", path: "tarwin/decisions/ld/ld-075-require-the-return-address-signing-marker-in-aarch64-7b61f04e")
enum DecisionLD075RequireTheReturnAddressSigningMarker7B61F04E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Require the return-address-signing marker in aarch64 CIEs: for an aarch64 image, every `.eh_frame` CIE augmentation string must contain `B`. Non-aarch64 CIEs are unconstrained.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.6.2 requires the CIE of aarch64 functions to record return-address signing. In the aarch64 DWARF CFI extension the signing state column exists only when the augmentation string carries `B`, so a CIE without the marker cannot record signing at all.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1078, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
