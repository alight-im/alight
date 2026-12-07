import DocKit

/// DocKit conversion of `BO-116` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-116 — X64WakeupMailboxTransaction is the composition-owned x64 mailbox doorbell.", path: "tarwin/decisions/bo/bo-116-x64wakeupmailboxtransaction-is-the-composition-owned-x64-021ec6de")
enum DecisionBO116X64wakeupmailboxtransactionIsTheCompositionOwnedX64021EC6DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `X64WakeupMailboxTransaction` is the composition-owned x64 mailbox doorbell. It validates the exact admitted mailbox mapping, the inventory request's encodable non-broadcast APIC identity, the nonzero page-aligned below-1-MiB copied trampoline page and containment of the possibly unaligned ACPI entry inside that page before any write, then writes APIC identifier, wakeup vector and zero command-reserved bytes, publishes command Wake last across a release fence and polls the command word by volatile load until firmware clears it. Bytes in the OS and firmware reserved regions are never written. The acknowledgment uses IM-039's ten-second processor-online budget through the architecture's monotonic nanosecond clock; a timeout is terminal `acknowledgmentTimeout` evidence after the request has been written, never a reason to fall back to INIT-SIPI-SIPI, because ACPI has no cancellation and a second doorbell could start the same processor twice. Successful acknowledgment returns the exact volatile-poll count as boot evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires exact processor startup evidence, while the ACPI mailbox is a live firmware transaction rather than a passive table. Total validation before the first write keeps substitution and malformed transition evidence out of the one command ACPI cannot cancel; release ordering makes the payload visible before the doorbell, and terminal timeout evidence prevents a second mechanism from starting the same processor twice. Tests: `X64WakeupMailboxTransactionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 211, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
