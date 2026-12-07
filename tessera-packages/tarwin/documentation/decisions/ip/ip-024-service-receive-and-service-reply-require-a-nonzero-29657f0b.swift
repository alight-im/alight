import DocKit

/// DocKit conversion of `IP-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-024 — Service.receive and Service.reply require a nonzero handle-array address to be 8-byte…", path: "tarwin/decisions/ip/ip-024-service-receive-and-service-reply-require-a-nonzero-29657f0b")
enum DecisionIP024ServiceReceiveAndServiceReplyRequire29657F0B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Service.receive and Service.reply require a nonzero handle-array address to be 8-byte aligned, exactly as Channel.write/read and ring channel messages do. A zero-length handle array needs no address or alignment.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The service messages carry the same handle arrays as channel messages, but the private service-call section does not repeat their operand alignment rule. Rejecting misaligned vectors as InvalidArgument keeps one user-memory contract across every handle-list copy and avoids architecture-dependent unprivileged unaligned accesses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1401, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
