import DocKit

/// DocKit conversion of `NET-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-080 — The release reports zero-copy stream sources make when a connection no longer needs…", path: "tarwin/decisions/net/net-080-the-release-reports-zero-copy-stream-sources-make-a059c99b")
enum DecisionNET080TheReleaseReportsZeroCopyStreamA059C99B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The release reports zero-copy stream sources make when a connection no longer needs them are `TcpReferenceReleaseTable` (`tarwin-net/Sources/TarwinNet/TcpReferenceReleaseTable.swift`, compiled by `check-kernel-profile.sh`) in words the owner supplies, sized by `storageWords(capacity:)`. Each report is one inline record holding the source and whether every byte was acknowledged, linked in reporting order and found by source through an open-addressed index at most half full and closed by backward-shift deletion. The queue is doubly linked so a source withdrawal retires its undrained report without scanning unrelated reports; draining walks only the reports made. Admission of a full table fails without changing it; `move(into:)` carries every report, name and queue position into larger owner storage. `TcpReferenceSink` remains the hosted owner that starts at sixteen reports and doubles the storage when admission does not fit; a kernel composition sizes the table once and uses it directly. `tests/TarwinNetTests/TcpReferenceReleaseTable.swift` checks order, withdrawal, growth and reattachment against a model and measures withdrawal among 64 and 32768 unrelated reports.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires pinned sender memory to remain owned by the caller until the stream no longer needs it, and the kernel profile (AC-008, NET-036) allows no array. The sink was a growing array, so its reports lived in hosted array storage rather than owner-supplied words, and a withdrawal scanned every unrelated report. Exact source lookup is required because cancellation names one source; reporting order is kept because releases are ownership events of the worker.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the array behind the hosted sink (not expressible in the profile, with allocation as it grows). Scan all undrained reports for a withdrawal (cost grows with unrelated completions). Store the report inside the source hold (the hold is retired when the report is made, while the report must live until the worker drains it). Drop ordering (correctness does not depend on it, but changing the ownership release order would make host behavior needlessly divergent).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1983, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
