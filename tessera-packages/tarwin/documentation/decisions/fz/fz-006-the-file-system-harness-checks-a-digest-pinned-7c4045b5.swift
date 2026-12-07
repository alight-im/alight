import DocKit

/// DocKit conversion of `FZ-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-006 — The file-system harness checks a digest-pinned TRFS mount by differential against a…", path: "tarwin/decisions/fz/fz-006-the-file-system-harness-checks-a-digest-pinned-7c4045b5")
enum DecisionFZ006TheFileSystemHarnessChecksA7C4045B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The file-system harness checks a digest-pinned TRFS mount by differential against a known volume it wrote through the volume's own interface: after any patch, block copy or unreadable block, every lookup, listing, length, page and link target either equals the untampered answer or is a failure, and the pinned mount refuses a create. An unpinned mount of tampered media is only required not to trap, to keep reads within a page and to keep listing and lookup in agreement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires the pinned-root and tampered-media cases but does not say what an unpinned mount of damaged media must answer; the pinned differential is the property that follows from authenticated roots without assuming the on-disk layout, so the oracle stays independent of the implementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2305, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
