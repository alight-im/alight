import DocKit

/// DocKit conversion of `BO-142` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-142 — The aarch64 and rv64 transport-specific startup drives bind the secondary kernel entry…", path: "tarwin/decisions/bo/bo-142-the-aarch64-and-rv64-transport-specific-startup-drives-38fac828")
enum DecisionBO142TheAarch64AndRv64TransportSpecific38FAC828 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 and rv64 transport-specific startup drives bind the secondary kernel entry point to the admitted usable-memory inventory before any doorbell. An entry inside any usable region is exact pre-machine `startupEntryInUsableMemory` evidence naming the entry and inventory index. Containment is half-open, so an entry at the exact end of a usable region is outside the inventory and manufactures no refusal. Positive containment in kernel image memory remains caller evidence because the boot-information block carries the kernel base without its extent. The x64 drives carry no such refusal because BO-139 requires their architectural entry, the copied trampoline page, inside exactly one usable region.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        CPU_ON and `hart_start` release the secondary directly at the entry in kernel memory, while allocator-usable memory can never be that kernel image: memory the boot allocator may hand out and overwrite cannot hold code for a processor not yet started. Refusing only the provable negative case closes the allocator-memory doorbell without inventing an extent proof the handoff does not carry. The refusal shares the drives' validation order after transport and mechanism evidence and before consumption, is pre-machine and consumes nothing, so a corrected entry still reaches the one drive attempt. Tests: `EarlyBootCompositionTests` PSCI and SBI usable-memory entry cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 68, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
