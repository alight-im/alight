import DocKit

/// DocKit conversion of `BO-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-110 — EarlyBootComposition is the kernel's one machine-reaching early-boot sequence…", path: "tarwin/decisions/bo/bo-110-earlybootcomposition-is-the-kernel-s-one-machine-reaching-cfb7ee9b")
enum DecisionBO110EarlybootcompositionIsTheKernelSOneCFB7EE9B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EarlyBootComposition` is the kernel's one machine-reaching early-boot sequence, threading real artifacts through the heap establishment ordering evidence rather than asserting ordering alone. Handoff admission runs the structural proof itself; memory-inventory establishment re-walks the same pinned map bytes admission validated, computing the usable-memory total from kind-0 descriptors in checked arithmetic — bytes malformed after admission are mutation evidence, a wrong map address is caller substitution, and an overflowing or zero total is exact terminal evidence. Processor publication records only the startup controller's own all-or-nothing publication count. Machine security activation requires the capability reduction's completed machine-wide answer over exactly the published population; a population mismatch is exact evidence that the security answer does not describe the machine's processors. The terminal heap establishment derives its sizing from the inventory's computed usable-memory evidence, never from a caller-supplied total, so the 4 MiB-through-512 MiB sixteenth policy is bound to the admitted machine. Phase preconditions gate on the composition's artifact evidence before any work, so a refused transition changes no state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IM-044's composition is credible only when its ordering evidence is carried by the artifacts whose proofs it orders. Re-walking admitted bytes detects mutation or caller substitution, exact population matching prevents activating security for a different processor set, and deriving the heap size from inventory evidence keeps the §14.4 policy bound to the admitted machine. Tests: `EarlyBootCompositionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 248, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
