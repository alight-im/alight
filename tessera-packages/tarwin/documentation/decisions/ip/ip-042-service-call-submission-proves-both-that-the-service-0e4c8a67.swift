import DocKit

/// DocKit conversion of `IP-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-042 — Service-call submission proves both that the Service witness belongs to the exact…", path: "tarwin/decisions/ip/ip-042-service-call-submission-proves-both-that-the-service-0e4c8a67")
enum DecisionIP042ServiceCallSubmissionProvesBothThat0E4C8A67 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Service-call submission proves both that the Service witness belongs to the exact channel pair and that the write originates at the end opposite the bound server end before attempting either donation or the ordered fallback. A same-end or unbound submission is InvalidArgument and consumes neither waiter nor handles. A valid request still uses the channel fallback whenever no direct donation is available, including an inline-sized request submitted while no server thread is waiting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 16.4 binds a Service object to the server end of a channel and requires direct switching only when a server thread is waiting. Without direction and binding validation, a failed fast-path probe could fall through to an ordinary write in the wrong direction or on another channel, producing bytes Service.receive could never drain and potentially waking or consuming the wrong state. Rejecting that misuse preserves transport ownership while retaining the spec-required queued path for calls that merely have no current donation target.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1528, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
