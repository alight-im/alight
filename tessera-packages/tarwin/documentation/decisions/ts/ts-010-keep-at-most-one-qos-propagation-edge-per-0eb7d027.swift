import DocKit

/// DocKit conversion of `TS-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-010 — Keep at most one QoS-propagation edge per waiter in caller-pinned kernel storage…", path: "tarwin/decisions/ts/ts-010-keep-at-most-one-qos-propagation-edge-per-0eb7d027")
enum DecisionTS010KeepAtMostOneQosPropagation0EB7D027 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keep at most one QoS-propagation edge per waiter in caller-pinned kernel storage, replacing it when the thread changes what it waits on. Transitive queries walk every edge source for at most one step per slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 requires propagation through several wait kinds but not a graph representation. A thread cannot block in more than one wait at once; caller storage avoids implicit allocation and the step bound makes cycles finite without recursion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 547, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
