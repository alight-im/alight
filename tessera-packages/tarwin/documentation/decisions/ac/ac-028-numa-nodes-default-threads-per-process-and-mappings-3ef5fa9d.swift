import DocKit

/// DocKit conversion of `AC-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-028 — NUMA nodes, default threads per process and mappings per process have no guest case.", path: "tarwin/decisions/ac/ac-028-numa-nodes-default-threads-per-process-and-mappings-3ef5fa9d")
enum DecisionAC028NumaNodesDefaultThreadsPerProcess3EF5FA9D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        NUMA nodes, default threads per process and mappings per process have no guest case.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        No kernel package on main holds a mechanism enforcing them (only the policy ceiling for threads exists), so there is nothing to drive; per AC-026 those keys stay NOT VERIFIED until the owning subsystem lands the mechanism.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2232, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
