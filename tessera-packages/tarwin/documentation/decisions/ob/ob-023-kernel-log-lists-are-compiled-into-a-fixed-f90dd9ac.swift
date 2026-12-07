import DocKit

/// DocKit conversion of `OB-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-023 — Kernel log lists are compiled into a fixed 119-outcome category/level matrix when installed.", path: "tarwin/decisions/ob/ob-023-kernel-log-lists-are-compiled-into-a-fixed-f90dd9ac")
enum DecisionOB023KernelLogListsAreCompiledIntoF90DD9AC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel log lists are compiled into a fixed 119-outcome category/level matrix when installed. Entries are exact `tessera.kernel` triples, the first matching entry wins, an unmatched entry disables, and control input is limited to 4,096 entries and is consumed to its end even after every distinct outcome has matched. `sample` is deterministic one-in-sixty-four per triple: the first occurrence is recorded and the next sixty-three are filtered. The hot disabled path performs the fixed matrix lookup and one equality comparison before timestamping, message evaluation, ring work or sampling-state mutation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 28.1 incorporates Ember's ordered enable/disable/sample log-list semantics but does not define a wire format, sampling rate or how the one-comparison disabled cost survives ordered matching. Because the kernel subsystem has only seventeen categories and seven levels, compiling the list makes the exact rule semantics finite and keeps the hot path independent of list length. A deterministic rate is testable, allocation-free and stable across architectures; bounding control input prevents a malformed service update from making installation unbounded while leaving every useful distinct triple representable many times over; consuming the complete input prevents unreadable trailing input from disappearing behind redundant full-matrix coverage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 413, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
