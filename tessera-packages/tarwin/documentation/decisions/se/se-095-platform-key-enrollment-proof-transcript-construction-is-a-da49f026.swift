import DocKit

/// DocKit conversion of `SE-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-095 — Platform-key enrollment proof transcript construction is a fallible prewrite boundary…", path: "tarwin/decisions/se/se-095-platform-key-enrollment-proof-transcript-construction-is-a-da49f026")
enum DecisionSE095PlatformKeyEnrollmentProofTranscriptConstructionDA49F026 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Platform-key enrollment proof transcript construction is a fallible prewrite boundary in `tarwin-security/Sources/TarwinSecurityService/PlatformKeyEnrollment.swift`. `writePlatformKeyEnrollmentTranscript` proves the DER length inside the platform bound, both public-key lengths, the exact output length and disjointness of the DER and both public-key inputs from the whole output before writing its first byte; intervals that merely touch end to start remain valid. A malformed shape or overlap is a write-nothing false result, and enrollment-proof verification propagates that refusal rather than signing or verifying transcript bytes whose construction depended on storage addresses. The interval proof itself is overflow-checked, so an address interval leaving the machine address space is not evidence of disjointness.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SE-082 made the complete enrollment record write-nothing on refusal, but the public transcript constructor still wrote unconditionally after a caller-supplied length conversion. A short output could be overrun, an oversized DER length could trap before the platform bound was applied, and an overlapped key or DER input could be rewritten while later transcript bytes were still being copied. Although proof verification normally catches a corrupted transcript, the constructor is itself a security-service boundary and must fail exactly before memory outside the output or input-dependent bytes are written. Tests: `testTranscriptConstructionRefusesBadShapeBeforeWriting`, `testTranscriptConstructionRefusesOverlappingInputBeforeWriting`, `testTranscriptConstructionAdmitsEndToStartInputAndOutput`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 84, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
