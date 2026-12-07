import DocKit

/// DocKit conversion of `BO-134` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-134 — x64 multiprocessor-wakeup discovery carries the exact checksum-covered ACPI root-chain…", path: "tarwin/decisions/bo/bo-134-x64-multiprocessor-wakeup-discovery-carries-the-exact-f63adbb5")
enum DecisionBO134X64MultiprocessorWakeupDiscoveryCarriesTheF63ADBB5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 multiprocessor-wakeup discovery carries the exact checksum-covered ACPI root-chain extents through `ACPIX64WakeupMailboxDiscoveryEvidence`, just as processor inventory does. `admitACPIX64WakeupMailbox` remains the compatibility surface returning only the optional mailbox, while `EarlyBootComposition.admitX64WakeupMailbox` uses the locating form and binds the complete RSDP, XSDT and MADT extents against the same immutable memory-map bytes before accepting either a present mailbox or an absent-mechanism answer as firmware evidence. Allocator overlap or missing non-allocator backing anywhere in the chain is exact `wakeupMailboxACPIOwnership` evidence and leaves the mechanism artifact absent; only after that ownership proof does the existing mailbox-page acpiNVS and first-use binding run. Validation remains inert and one-shot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Startup-doorbell authority can never treat allocator-owned or unbacked ACPI bytes as firmware evidence merely because their checksums were valid in one reading. The root chain is the machine's multiprocessor-wakeup inventory, so its bytes must be proven immutable before either the present-mailbox or absent-mechanism answer exists, with overlap and coverage failures exact rather than a later binding ambiguity (ACPI 6.6 §5.2, with BO-133, BO-115 and BO-110).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 118, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
