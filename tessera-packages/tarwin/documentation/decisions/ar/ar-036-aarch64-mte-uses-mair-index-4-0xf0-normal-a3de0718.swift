import DocKit

/// DocKit conversion of `AR-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-036 — AArch64 MTE uses MAIR index 4 (0xf0, normal tagged write-back) for tag-capable leaves…", path: "tarwin/decisions/ar/ar-036-aarch64-mte-uses-mair-index-4-0xf0-normal-a3de0718")
enum DecisionAR036Aarch64MteUsesMairIndex4A3DE0718 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AArch64 MTE uses MAIR index 4 (`0xf0`, normal tagged write-back) for tag-capable leaves and is selected only after machine-wide FEAT_MTE2 proof. HCR_EL2.ATA bit 56 is published only with the feature, and TBI0/TBI1 are then enabled with TBID1 and TCMA1: kernel data pointers may use the match-all tag while instruction-fetch top bytes stay significant; TCMA0 remains clear so a user allocation tagged `0xf` is still checked. Release applications use asymmetric checking only with machine-wide MTE3; MTE2-only machines fail closed to synchronous application checking, as do system processes, drivers and development builds. Per-CPU control bit zero re-enables synchronous checking immediately after exception entry because entry sets PSTATE.TCO, and bit one makes context switch perform a DSB, consume TFSRE0_EL1/TFSR_EL2 and preserve the exact two-bit fault evidence in machine-context word 640. Tagged constructors exist both for user pages/32 MiB blocks and privileged direct-map blocks; compression and swap tag images are 512 bytes per 16 KiB page, even granules in low nibbles and odd granules in high nibbles.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.11 and 14.3 require process modes, random tagged kernel heap memory, compression/swap preservation and checked kernel user copies, but do not choose MAIR/TCR details, MTE2-only fallback behavior or where asynchronous evidence crosses the scheduler boundary. Enabling user match-all checking avoids a hole in which the all-ones tag bypasses user heap isolation, while kernel match-all is needed for canonical untagged kernel references to tagged memory. MTE2-only hardware cannot implement the specified asymmetric application mode, so synchronous checking is the narrow behavior that never weakens tag enforcement. A switch boundary is the first point at which asynchronous CPU-wide evidence can be attributed to the outgoing thread without inventing an address or precision the architecture does not supply.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1560, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
