import DocKit

/// DocKit conversion of `AH-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-085 — tarwin-arch-hosted/conformance (TarwinHostedConformance) is the hosted conformance…", path: "tarwin/decisions/ah/ah-085-tarwin-arch-hosted-conformance-tarwinhostedconformance-is-7dfa0568")
enum DecisionAH085TarwinArchHostedConformanceTarwinhostedconformanceIs7DFA0568 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-arch-hosted/conformance` (`TarwinHostedConformance`) is the hosted conformance execution: the section 34.1 kernel conformance suites run natively, each case booting its own `HostedMachine` with a manual counter and driving the kernel packages' production code on its virtual CPUs through the `kernel-ports` conformances, so a scheduler selection is the production run queue's and object enforcement is TarwinObject's own handle table. Its evidence envelope is deliberately unacceptable to the acceptance controller: the headers `tarwin-hosted-conformance`/`tarwin-hosted-case` seal nothing the controller knows, the index names the system `tarwin-hosted`, and the output directory must not pre-exist, while the case rows inside use the exact acceptance outcome vocabularies so a capture diffs row-for-row against the on-target run of the same key. Cases are deterministic (manual counter advanced only by the case), sequential, one machine each, and a machine refusal is not-verified rather than a pass.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md HS-017 makes hosted runs extra evidence that must never substitute for the aarch64, x64 and rv64 results of section 1.4, and the spec does not say how hosted execution is wired. Booting one machine per case keeps frame, accounting and fault state from leaking between cases; a manual counter makes evidence a function of the kernel code rather than host scheduling; distinct headers and the `tarwin-hosted` system name implement HS-017 structurally instead of by a warning, in the spirit of AC-006. The first wiring covers the object population and handle lifetime of the Objects and IPC suite and the precedence, fairness, starvation-bound, deadline-admission, kernel floating-point bracket and lazy extended-vector cases of the Scheduling suite; the interactive targets of section 12.11 are trace measurements and stay QEMU evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2958, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
