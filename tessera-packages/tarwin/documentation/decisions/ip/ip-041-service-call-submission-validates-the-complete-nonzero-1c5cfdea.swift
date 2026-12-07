import DocKit

/// DocKit conversion of `IP-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-041 — Service-call submission validates the complete nonzero-transaction request shape before…", path: "tarwin/decisions/ip/ip-041-service-call-submission-validates-the-complete-nonzero-1c5cfdea")
enum DecisionIP041ServiceCallSubmissionValidatesTheComplete1C5CFDEA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Service-call submission validates the complete nonzero-transaction request shape before choosing between direct donation and the channel fallback. Only an oversized but otherwise valid request may be queued; response-shaped, event-shaped, short or cross-transaction bytes fail as InvalidArgument without consuming the waiter or handles.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-036 validated at the direct-switch boundary but left the fallback able to reinterpret malformed input as ordinary channel bytes. Such bytes cannot be admitted by queued Service.receive under IP-040 and can never produce a matched reply, so queueing them would strand the call and destroy the distinction between a transport write and a service request. Valid oversize input still uses the channel path required by section 16.4.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1527, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
