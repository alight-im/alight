import DocKit

/// DocKit conversion of `IP-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-014 — Every consumed namespace-zero ring submission either moves exactly-once completion…", path: "tarwin/decisions/ip/ip-014-every-consumed-namespace-zero-ring-submission-either-moves-251e0f53")
enum DecisionIP014EveryConsumedNamespaceZeroRingSubmission251E0F53 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every consumed namespace-zero ring submission either moves exactly-once completion ownership to its backend or immediately queues one terminal completion in the capturing port. A malformed fixed frame completes InvalidArgument with kind User while echoing only the fixed key lane; a nonzero namespace or unknown core opcode completes Unsupported with the raw opcode in detail; malformed operands of a known core opcode complete InvalidArgument with that operation's natural completion kind. Channel write/read ring operations complete as kind Io with result0 bytes and result1 handles; Channel.call remains kind Service. Temporary backend or completion capacity leaves the record unacknowledged rather than dropping it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ring submission has no synchronous return path, yet section 10.5 requires operations to be consumed from untrusted shared memory and LibTessera section 2.4 requires asynchronous submissions to produce exactly one completion. Failing closed with a terminal error is the only behavior that neither silently loses user operations nor corrupts ring ordering. The natural-kind rules preserve the existing completion taxonomy; capacity backpressure is temporary, unlike validation failure, so retrying the record is required.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 690, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
