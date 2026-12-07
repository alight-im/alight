import DocKit

/// DocKit conversion of `LD-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-029 — Enforce certificate time validity during TIR chain validation: parse only strict DER…", path: "tarwin/decisions/ld/ld-029-enforce-certificate-time-validity-during-tir-chain-1521e557")
enum DecisionLD029EnforceCertificateTimeValidityDuringTir1521E557 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Enforce certificate time validity during TIR chain validation: parse only strict DER UTCTime/GeneralizedTime seconds-and-Z forms with valid calendar dates and RFC 5280 time-tag century selection; when a trusted Unix time is supplied every certificate must contain that time in its validity interval, and each developer leaf interval must span at most 182 days. QEMU authentication passes the same trusted UTC instant used for enrollment validation into boot-set, kernel, user-image and debug-SDK chain checks.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR intake requires certificate validity and section 29.4 limits development leaf validity to 182 days. Loose or absent time parsing would admit malformed, expired, not-yet-valid or long-lived development credentials even when their signatures verify.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 885, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
