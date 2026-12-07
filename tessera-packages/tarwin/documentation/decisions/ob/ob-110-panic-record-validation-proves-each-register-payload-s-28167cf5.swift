import DocKit

/// DocKit conversion of `OB-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-110 — Panic-record validation proves each register payload's status semantics, and the…", path: "tarwin/decisions/ob/ob-110-panic-record-validation-proves-each-register-payload-s-28167cf5")
enum DecisionOB110PanicRecordValidationProvesEachRegister28167CF5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Panic-record validation proves each register payload's status semantics, and the capture writer refuses a snapshot whose status does not satisfy them before starting a record. A payload whose status is one of the four captured stop sources must carry at least one architecture register byte after that status; the offline (`0xfe`) and unresponsive (`0xff`) markers are exactly the four-byte CPU index plus the status byte with no fabricated register bytes; every other status value is noncanonical.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-006 defines the status byte as the only way §28.4 can account for a CPU that supplied no registers. OB-017's ordering and count checks alone accepted a captured marker with no registers, fabricated bytes after an absent-CPU marker or an unknown status as complete evidence whenever the checksum matched. Making the payload semantics part of both production and validation keeps the reserved record's completeness proof exact without coupling the trace format to any architecture's register width.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3118, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
