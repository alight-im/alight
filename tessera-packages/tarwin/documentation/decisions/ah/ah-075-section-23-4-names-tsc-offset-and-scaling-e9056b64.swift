import DocKit

/// DocKit conversion of `AH-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-075 — Section 23.4 names TSC offset and scaling among the architectural timer hardware, but…", path: "tarwin/decisions/ah/ah-075-section-23-4-names-tsc-offset-and-scaling-e9056b64")
enum DecisionAH075Section234NamesTscOffsetE9056B64 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 23.4 names TSC offset and scaling among the architectural timer hardware, but does not state a scaling format, and the architectures do not share one. In the hosted unit a guest CPU's counter is the machine counter multiplied by a fixed-point ratio and then reduced by its virtual counter offset in wrapping `UInt64` arithmetic (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Virtualization.swift`). The ratio has 32 fractional bits: `HostedVirtualizationUnit.guestCounterScaleOne` (`2^32`) is the machine rate, `0x1_8000_0000` is 1.5. The product is taken exactly and the scaled value is the low 64 bits of the product shifted down by the 32 fractional bits, so it wraps as the counter does rather than saturating or becoming wider. A zero ratio is refused: it is no oscillator. `HostedVirtualizationUnit` can be made with `counterScaling: false` for a machine whose virtualization hardware has no scaling, in which case `setCounterScaling` is false and the ratio remains one; scaling a confidential guest's counter is open only before activation, as its offset already was.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        x64 TSC scaling is a hardware multiplier rather than a second oscillator, while Arm's counter offset and RISC-V's timer delta do not scale. A fixed-point ratio is the common hardware fact the kernel needs without inventing a precise clock model: multiplication is exact, cheap and constant-time, and truncation is what a fixed-point counter produces. Applying scaling before the offset lets one offset describe a displacement of the guest's own visible count; making scaling optional keeps aarch64-like and rv64-like machines honest rather than reporting a feature they do not have. `VirtualizationTests` covers the rate, truncation, wrap, refusal and absent feature, and `HostedMachineBenchmarks.testGuestCounterScalingDoesNotGrowWithMachineSize` measures the read and the write.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2083, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
