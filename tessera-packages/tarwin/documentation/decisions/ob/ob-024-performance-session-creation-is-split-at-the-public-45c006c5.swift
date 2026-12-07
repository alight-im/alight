import DocKit

/// DocKit conversion of `OB-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-024 — Performance-session creation is split at the public native boundary: owned…", path: "tarwin/decisions/ob/ob-024-performance-session-creation-is-split-at-the-public-45c006c5")
enum DecisionOB024PerformanceSessionCreationIsSplitAt45C006C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Performance-session creation is split at the public native boundary: owned thread/process sessions have no system-scope parameter path, and system-wide sessions require the pinned object registered as the singleton Debug resource. The prior scalar debug fact is confined to the module-internal object state machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 gives owners access to their own thread or process counters but requires the Debug resource for system-wide access. One public boolean-parameter creation API made the difference a caller-supplied scalar rather than object authority and allowed a composition to widen scope accidentally. Separate public entry points make the two normative authority relationships explicit while reusing the same noncopyable session implementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 414, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
