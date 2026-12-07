import DocKit

/// DocKit conversion of `BO-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-114 — The x64 multiprocessor-wakeup mailbox becomes boot evidence only through…", path: "tarwin/decisions/bo/bo-114-the-x64-multiprocessor-wakeup-mailbox-becomes-boot-2cc18185")
enum DecisionBO114TheX64MultiprocessorWakeupMailboxBecomes2CC18185 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 multiprocessor-wakeup mailbox becomes boot evidence only through `X64WakeupMailboxBinding.admit`, which proves the MADT-admitted mailbox against the immutable handoff memory map and caller-pinned physical memory before any first use. Exactly one acpiNVS entry must cover the whole 4 KiB page: a base no entry covers is `mailboxBaseUncovered`, a covering entry of any other kind is `mailboxCoverageNotNVS` — terminal wherever the entry ends, because memory that is not acpiNVS is never the mailbox's backing — and an NVS entry ending inside the page is `fragmentedMailboxCoverage`, since IM-056 admits one covering entry rather than piecewise ownership. The command word must read Noop through the pinned window before first use; bytes outside the window are `mailboxCommandUnpinned` because validation that reads memory the caller never pinned is no validation, and a nonzero command is `mailboxCommandNotNoop`, a transaction ACPI gives no cancellation for. The pinned map bytes are rewalked under the same checked cursor the inventory establishment uses: short bytes are `truncatedMemoryMap` substitution evidence and a malformed descriptor names its index as mutation evidence. The binding is evidence only — the composition that owns the firmware mapping performs the architectural write, release ordering and bounded acknowledgment poll — and validation changes no state and writes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.1 and 6.7 make processor startup firmware evidence exact, while the wakeup mailbox is both memory the firmware owns after boot and a live command transaction. Proving the mailbox against the immutable handoff map before use prevents ordinary RAM or fragmented firmware ownership from becoming startup authority, and reading the command only through caller-pinned memory keeps validation itself inside the memory the composition proved. Leaving the architectural write and acknowledgment protocol to the composition preserves the separation between immutable evidence admission and machine ownership. Tests: `X64WakeupMailboxBindingTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 217, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
