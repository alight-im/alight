import DocKit

/// DocKit conversion of `SE-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-099 — Attestation-statement issuance proves transcript and quote storage disjoint before…", path: "tarwin/decisions/se/se-099-attestation-statement-issuance-proves-transcript-and-quote-d88d2571")
enum DecisionSE099AttestationStatementIssuanceProvesTranscriptAndD88D2571 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Attestation-statement issuance proves transcript and quote storage disjoint before writing the first transcript byte. `issueAttestationStatement` validates both whole caller-supplied storage intervals, with overflow-checked addresses, immediately after nonce and certificate shape admission and before transcript construction; overlap is a write-nothing refusal and the quote backend is never invoked. Intervals that merely touch end to start remain valid. The successful operation still produces the canonical transcript first and gives the backend exactly that immutable byte sequence plus disjoint quote output.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SE-020 fixed the canonical transcript and SE-095/SE-096 fixed write-nothing construction in adjacent security-service records, but issuance checked transcript/quote overlap only after the transcript had already been written. A caller using two subranges of one allocation therefore received a refusal that still emitted most of an attestation transcript, and a backend-aware composition could observe failure behavior depending on storage layout. Moving the proof before construction keeps the refusal exact without allocation or changing the canonical wire format. Tests: `testIssueAttestationFailsClosedForBadEvidenceQuoteOrStorage`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 46, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
