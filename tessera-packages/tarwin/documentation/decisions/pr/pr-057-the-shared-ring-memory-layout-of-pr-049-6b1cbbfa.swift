import DocKit

/// DocKit conversion of `PR-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-057 — The shared ring memory layout of PR-049 is implemented once in…", path: "tarwin/decisions/pr/pr-057-the-shared-ring-memory-layout-of-pr-049-6b1cbbfa")
enum DecisionPR057TheSharedRingMemoryLayoutOf6B1CBBFA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The shared ring memory layout of PR-049 is implemented once in `TarwinProbe/RingMemory.swift`: byte 0 is the producer head, byte 64 the consumer tail, records begin at byte 128, and `probeRingMemorySlots` returns exactly the backing extent the kernel producer takes. `ProbeRingMemoryView` is the service/user consuming end: it resumes a replacement consumer at the shared tail, acquires the head for each step, copies one complete fixed-size record before invoking its sink, and publishes the tail only after acceptance. Attach resets both cursors through the same layout code.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 requires rings to user space, while PR-049 fixed only the memory layout. Without one shared implementation every service would rederive offsets, cursor ordering and replacement behavior; a wrong initial cursor or early tail release loses or replays probe evidence even though the kernel producer and PR-017 cursor are correct. Keeping the view in the probe package preserves the kernel/user boundary without making the kernel trust consumer memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3074, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
