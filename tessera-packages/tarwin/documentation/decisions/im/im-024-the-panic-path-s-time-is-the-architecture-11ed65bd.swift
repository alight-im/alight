import DocKit

/// DocKit conversion of `IM-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-024 — The panic path's time is the architecture's counter scaled by its stated frequency…", path: "tarwin/decisions/im/im-024-the-panic-path-s-time-is-the-architecture-11ed65bd")
enum DecisionIM024ThePanicPathSTimeIs11ED65BD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic path's time is the architecture's counter scaled by its stated frequency: CNTFRQ_EL0 on aarch64, CPUID leaf 15h or 16h on x64, the device tree's `/cpus` `timebase-frequency` on rv64. Where the machine states none the time is zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The panic sequence needs monotonic nanoseconds with interrupts masked and no timer subsystem; a frequency the machine does not state cannot be invented. Calibration belongs to the time composition.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        A fixed assumed frequency (rejected: wrong on every other machine).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2267, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
