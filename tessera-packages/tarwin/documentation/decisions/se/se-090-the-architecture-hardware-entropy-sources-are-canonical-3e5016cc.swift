import DocKit

/// DocKit conversion of `SE-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-090 — The architecture hardware entropy sources are canonical-collector adapters in…", path: "tarwin/decisions/se/se-090-the-architecture-hardware-entropy-sources-are-canonical-3e5016cc")
enum DecisionSE090TheArchitectureHardwareEntropySourcesAre3E5016CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The architecture hardware entropy sources are canonical-collector adapters in `tarwin-security/random/Sources/TarwinArchEntropy`: aarch64 renames the exact word/busy/failure outcomes of the processor or TRNG-firmware source; x64 RDSEED construction requires machine-wide feature evidence and maps one architectural underflow attempt to transient busy; rv64 assembles four sixteen-bit Zkr samples into one little-endian word, preserves already drawn partial samples across BIST or WAIT, bounds one word draw at four CSR polls, volatile-erases incomplete material and latches DEAD or malformed evidence independently of collector health. The canonical collector alone owns cross-sample health, retry budgeting, output byte order and output erasure; the architectural construction leaves compile only in kernel images.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 admits FEAT_RNG, RDSEED, Zkr, a TPM or a SoC TRNG as the hardware entropy source, while section 31 requires the kernel generator's freshly collected checked sample. After SE-089 the architectural primitives still had no canonical-source form: a machine composition would either duplicate retry and health policy per ISA or leave its boot seed unrefreshed by hardware. Adapter construction evidence stays outside the draw path because architectural absence is not transient entropy starvation, while rv64's sample assembly is part of the hardware interface rather than a second fill implementation. Tests: `ArchEntropyTests`; freestanding compile gate: `random/check-arch-entropy-embedded.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 122, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
