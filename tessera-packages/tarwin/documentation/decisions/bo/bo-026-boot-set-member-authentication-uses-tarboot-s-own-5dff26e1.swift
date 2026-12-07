import DocKit

/// DocKit conversion of `BO-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-026 — Boot-set member authentication uses tarboot's own streaming unkeyed BLAKE3-256…", path: "tarwin/decisions/bo/bo-026-boot-set-member-authentication-uses-tarboot-s-own-5dff26e1")
enum DecisionBO026BootSetMemberAuthenticationUsesTarboot5DFF26E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot-set member authentication uses tarboot's own streaming unkeyed BLAKE3-256 implementation over the `ByteSource` archive interface. The implementation keeps a 54-entry right-to-left chaining-value frontier in caller-owned storage, applies ROOT only to the final compression of the final tree node, compares all 32 expected directory bytes without an early-exit mismatch, and resets the frontier before every member. Empty input remains a valid BLAKE3 input even though every required boot-set member is independently nonempty.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.3 adopts the TIR archive container, whose member digests are BLAKE3-256, while BO-025 forbids depending on the hosted kernel loader in the boot profile. A streaming no-allocation digest is required before authenticated inventory can run in either the UEFI application or raw SoC payload; fixing root-flag placement and frontier reuse in the format decision removes ambiguity that would otherwise produce valid-looking but incompatible member hashes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 299, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
