import DocKit

/// DocKit conversion of `IM-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-055 — x64's ACPI multiprocessor-wakeup mailbox is admitted only in the exact ACPI 6.6 shape…", path: "tarwin/decisions/im/im-055-x64-s-acpi-multiprocessor-wakeup-mailbox-is-admitted-561ab061")
enum DecisionIM055X64SAcpiMultiprocessorWakeupMailbox561AB061 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64's ACPI multiprocessor-wakeup mailbox is admitted only in the exact ACPI 6.6 shape: type 0x10 length 24, mailbox version 1, zero reserved word, and a nonzero 4 KiB-aligned mailbox page wholly inside the validated byte source; malformed type-0x10 evidence makes the mechanism absent rather than letting a later entry be guessed at. The parser carries the reset vector as evidence but boot-time processor start does not use it: the mailbox is needed once for each secondary processor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires starting the processors firmware describes. ACPI defines the mailbox shape and says the reset vector only matters when a processor must be returned to mailbox polling; strict shape validation keeps ambiguous firmware fail-closed without preventing the ordinary one-shot boot start.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2298, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
