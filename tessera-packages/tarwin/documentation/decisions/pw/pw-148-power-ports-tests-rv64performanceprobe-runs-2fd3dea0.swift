import DocKit

/// DocKit conversion of `PW-148` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-148 — power-ports/tests/Rv64PerformanceProbe runs RvPerformancePort itself on QEMU against a…", path: "tarwin/decisions/pw/pw-148-power-ports-tests-rv64performanceprobe-runs-2fd3dea0")
enum DecisionPW148PowerPortsTestsRv64performanceprobeRuns2FD3DEA0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `power-ports/tests/Rv64PerformanceProbe` runs `RvPerformancePort` itself on QEMU against a machine-mode SBI firmware stand-in that implements the CPPC extension. The probe reuses the architecture package's rv64 firmware boot harness with only its pass marker changed, while this package owns the CPPC machine contract: desired-performance register 5, maximum-performance register 7 and reference performance counter 11 probe at the thirty-two bits the CPPC register table states, while writes of the read-only counter are denied. Through the port it proves that malformed functional-fixed-hardware descriptions never reach firmware; that probing narrows the table widths exactly; that a valid request reaches maximum before desired with the control value intact; that a value wider than either firmware-probed field is refused before any write; that a desired-write refusal follows the maximum write; that a maximum-write refusal suppresses the desired write; and that later use of the working target is undamaged. Firmware counts probes and write attempts and keeps a rolling journal of register number and value, so ordering and refusal evidence are observed at the machine boundary rather than inferred from a mock closure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Hosted tests cover register-description admission and the pure write sequence, but they cannot prove that the production port's two assembly calls make the exact SBI requests or that the ordering survives a real supervisor-to-machine boundary. QEMU's packaged firmware has no CPPC extension, so a stand-in is the only way to execute that boundary on the available machine while still using a real hart, real privilege transition and real `ecall` path. The boot harness remains shared because translation setup and control-flow integrity are the architecture's contract; the CPPC firmware is separate because the platform register contract belongs to this probe, not to the idle harness.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Testing `rvWritePerformance` only with Swift closures (rejected: the assembly register numbering, error mapping and firmware boundary would remain unexecuted). Copying the architecture package's idle firmware wholesale and adding unrelated suspend behavior (rejected: two machine contracts would drift and the performance probe does not need hart-state management). Treating QEMU's absent extension as a reason for no machine evidence (rejected: the port is firmware-facing precisely because machines supply CPPC in machine mode).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3131, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
