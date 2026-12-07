import DocKit

/// DocKit conversion of `IP-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-023 — Channel queue depth is a property of the fixed storage supplied at construction…", path: "tarwin/decisions/ip/ip-023-channel-queue-depth-is-a-property-of-the-b724747c")
enum DecisionIP023ChannelQueueDepthIsAPropertyB724747C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Channel queue depth is a property of the fixed storage supplied at construction: composition uses 1,024 lengths for the default queue and may supply up to 65,536 for the option in section 32. Ring channel copy/pin failure completes `InvalidArgument`, while `OutOfRange` remains reserved for object and message-limit violations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 32 states the default and optional maximum but does not say where the option is represented. The already fixed, caller-supplied queue storage is the bounded representation: accepting larger storage does not allocate or change the default. Section 10.3 requires user-copy faults to return InvalidArgument; ring submissions have no synchronous return, so their terminal completion must carry the same error rather than reclassifying a fault as a limit violation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1400, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
