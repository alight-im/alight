import DocKit

/// DocKit conversion of `AR-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-046 — The rv64 kernel IPIs (RvKernelIPI) are MSIs written to the target hart's supervisor…", path: "tarwin/decisions/ar/ar-046-the-rv64-kernel-ipis-rvkernelipi-are-msis-written-d8736b43")
enum DecisionAR046TheRv64KernelIpisRvkernelipiAreD8736B43 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 kernel IPIs (`RvKernelIPI`) are MSIs written to the target hart's supervisor IMSIC file with identities 1 (stop), 2 (remote call) and 3 (reschedule); device identities start at 4. `RvKernelIPIFilePlan` is the per-hart file programming that makes them deliverable. Kernel code that holds back ordinary interrupts for a long section writes eithreshold 2 rather than clearing sstatus.SIE, so stop is still delivered; there is no broadcast form, so stopping every hart is one write per hart. This also corrects decision AR-004's lane rule: a 64-bit supervisor sees only the even-numbered EIP/EIE registers, each 64 bits wide, so identity `n` is bit `n % 64` of register `base + 2 * (n / 64)`, and odd selects are refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 names the three uses and no encoding. An IMSIC ranks lower identities higher, so the lowest three put IPIs ahead of devices and stop ahead of everything. The supervisor ISA has no non-maskable interrupt, so the threshold is the only way to keep stop deliverable while ordinary interrupts are held back. The AIA specification states that with XLEN 64 the odd-numbered registers do not exist and selecting one raises an illegal-instruction exception; the 32-bit lanes of AR-004 would have trapped for identities 32 to 63 of every 64.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1736, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
