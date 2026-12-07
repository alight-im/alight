import DocKit

/// DocKit conversion of `OB-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-006 — The debug-image RSP stub supports stop reason, qSupported/thread/current/attached…", path: "tarwin/decisions/ob/ob-006-the-debug-image-rsp-stub-supports-stop-reason-cf9983b6")
enum DecisionOB006TheDebugImageRspStubSupportsCF9983B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debug-image RSP stub supports stop reason, qSupported/thread/current/attached discovery, thread selection, register read/write, bounded hex memory read/write, continue, step and detach. Memory reads are prevalidated before a reply starts; packet payloads are capped at 4,096 bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 names the protocol but not the minimum command set. These are the commands LLDB needs for basic inspection/control, and prevalidation prevents a malformed or unmapped access from becoming a torn protocol reply.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 396, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
