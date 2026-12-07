import DocKit

/// DocKit conversion of `AC-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-019 — Development-harness catalogs are fail-closed population catalogs: the three-ISA QEMU…", path: "tarwin/decisions/ac/ac-019-development-harness-catalogs-are-fail-closed-population-2a291c80")
enum DecisionAC019DevelopmentHarnessCatalogsAreFailClosed2A291C80 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Development-harness catalogs are fail-closed population catalogs: the three-ISA QEMU matrix plans the interrupt/timer row on aarch64, x64 and rv64 even while one architecture's freestanding harness is absent, and `tarwin-host-suites --all` includes the three-target freestanding compile gate as a script entry. An unavailable compiler, shell, emulator or harness is `not-verified`; a compile or diagnostic failure is `fail`; neither case is omitted merely to keep the development report green.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 8 and 34 require the kernel profile and per-architecture conformance evidence, but do not say how incomplete development diagnostics are represented while subsystems are still landing. Omitting a known-missing row would make the harness catalog depend on implementation progress and hide exactly the coverage it exists to measure. Keeping the row explicit preserves the distinction between missing evidence and a passed diagnostic without turning development output into acceptance evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 498, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
