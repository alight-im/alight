import DocKit

/// DocKit conversion of `BO-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-048 — The boot set's signature travels beside the archive as one detached TSG1 envelope (the…", path: "tarwin/decisions/bo/bo-048-the-boot-set-s-signature-travels-beside-the-f66f4788")
enum DecisionBO048TheBootSetSSignatureTravelsF66F4788 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The boot set's signature travels beside the archive as one detached TSG1 envelope (the same hybrid Ed25519 + ML-DSA-65 envelope format native-image signatures use) over the domain-separated transcript `"Tarwin boot set v1" || NUL || BLAKE3-256(complete archive)`, at the UEFI paths `\EFI\TARWIN\BOOT-A.SIG`, `BOOT-B.SIG` and `BOOT-RECOVERY.SIG` beside their `.TIR` objects. Verification is tarboot's fixed-storage composition `verifyBootSetArchiveSignature`: stream the whole archive once through BLAKE3, construct the transcript in caller-owned scratch, validate both certificate chains (purpose, time validity at the trusted instant, serial revocation against the train's canonical revocation member, trust-store anchoring of the exact decoded common root) and verify both signatures with the chain leaf keys. There is no single-algorithm, unsigned, embedded-signature or compressed-member fallback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.2 calls the boot set "one signed archive" verified against the platform key chain, but the TIRA container (TIR.md §29.6) defines no signature member and no boot-set signature transport is specified. The detached TSG1 envelope reuses the one hybrid signature format already normative for images; the domain-separated digest transcript commits the complete archive bytes, so member-level digests, measurement and signature verification cannot disagree about which bytes are authorized. The QEMU stage-0 pinned-enrollment path uses the same transcript and envelope, so debug and production share one wire format and differ only in trust evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1672, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
