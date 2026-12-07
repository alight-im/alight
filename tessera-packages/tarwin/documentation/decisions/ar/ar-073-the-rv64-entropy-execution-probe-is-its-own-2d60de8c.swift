import DocKit

/// DocKit conversion of `AR-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-073 — The rv64 entropy execution probe is its own machine-mode firmware…", path: "tarwin/decisions/ar/ar-073-the-rv64-entropy-execution-probe-is-its-own-2d60de8c")
enum DecisionAR073TheRv64EntropyExecutionProbeIs2D60DE8C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The rv64 entropy execution probe is its own machine-mode firmware (`tarwin-arch-rv64/tests/EntropyProbe/Boot.S`). QEMU's virt machine with no BIOS enters the kernel in machine mode, so the probe prelude opens the PMP for the supervisor, delegates exceptions, grants supervisor seed-CSR access through mseccfg.SSEED with user access clear, drops to supervisor mode, and answers the harness shutdown ecall through the virt machine's finisher. The run no longer depends on whether one OpenSBI build delegates Zkr, and it executes on any emulator with Zkr and ratified Smepmp access control. The whole harness executed on QEMU 7.2's experimental x-epmp composition: the delegation, supervisor polling of real ES16 words, the malformed-evidence refusal and both finisher exit paths. Positive ES16 validation could not complete there because that emulator sign-extends the seed CSR where the Zkr specification requires zero-extension; the probe's architectural malformed check refuses exactly that evidence, so a nonconforming machine can never pass as a positive run. The gate is the ratified smepmp property — experimental access-control drafts are not evidence platforms, as with the hypervisor rows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2870, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
