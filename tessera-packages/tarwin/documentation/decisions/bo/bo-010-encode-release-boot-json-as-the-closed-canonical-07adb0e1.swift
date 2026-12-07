import DocKit

/// DocKit conversion of `BO-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-010 — Encode release boot.json as the closed canonical object…", path: "tarwin/decisions/bo/bo-010-encode-release-boot-json-as-the-closed-canonical-07adb0e1")
enum DecisionBO010EncodeReleaseBootJsonAsThe07ADB0E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Encode release `boot.json` as the closed canonical object `{"flags":[...],"kernelOptions":[...],"securityVersion":N,"slot":"A|B|recovery"}` in exactly that lexicographic key order, with no whitespace. Flags are lowercase letters, digits and hyphens, at most 32 bytes, sorted bytewise without duplicates; kernel options are strictly increasing decimal bit numbers 0–63; the security version is a canonical JSON integer no larger than 2^53−1. The member is at most 4,096 bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 names the configuration contents but not their canonical spelling, and section 6.5 requires every boot set to carry a security version. Exact bytes are measured in PCR 9, so one closed spelling prevents semantic re-encoding or unauthenticated policy inputs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 273, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
