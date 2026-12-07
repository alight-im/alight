import DocKit

/// DocKit conversion of `IP-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-007 — Service waiters are kept in a bounded per-CPU registry supplied with fixed slots by the service owner.", path: "tarwin/decisions/ip/ip-007-service-waiters-are-kept-in-a-bounded-per-479777ce")
enum DecisionIP007ServiceWaitersAreKeptInA479777CE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Service waiters are kept in a bounded per-CPU registry supplied with fixed slots by the service owner. A failed direct-call attempt leaves the server token registered; only successful donation consumes it. When the request is instead committed to the ordinary channel queue, the fallback path first proves a message is present and then withdraws exactly one waiter so the server drains the older queued message before direct calls resume.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 permits several server threads to share one Service object and requires direct switching without a run-queue scan, but does not state where waiting-server tokens live or how they interact with the channel fallback. A per-CPU fixed registry preserves the no-scan scheduler boundary and bounded kernel memory, while the consume-on-success/wake-on-commit rule is the smallest ordering needed to prevent a parked server from sleeping behind an already queued request.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 683, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
