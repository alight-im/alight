import DocKit

/// DocKit conversion of `AR-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-059 — tarwin-arch-rv64/tests/ControlFlowProbe executes rv64 control-flow integrity on a hart…", path: "tarwin/decisions/ar/ar-059-tarwin-arch-rv64-tests-controlflowprobe-executes-rv64-b1fbc9bd")
enum DecisionAR059TarwinArchRv64TestsControlflowprobeExecutesB1FBC9BD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-arch-rv64/tests/ControlFlowProbe` executes rv64 control-flow integrity on a hart that implements Zicfilp and Zicfiss (QEMU 9.2 or later, named by `RV64_QEMU`; with an older emulator the script prints NOT RUN and that is not a pass). Its own machine-mode firmware starts the image with both features off and answers base `probe_extension`, FWFT set and get with the lock flag, and system reset. The run covers: the real kernel entry requesting and locking both; the observation of AR-057; forward-edge violations (no pad, wrong label) as exception 18 with stval 2; a backward-edge violation as 18 with stval 3; under Sv48 a write-only shadow-stack page refusing an ordinary store (access fault) while `ssamoswap.d` writes it; `tarwin_rv64_context_init` and a context-switch ping-pong with the real `ssp` and vector state; and a context block with an overwritten return address refused inside the switch. It also prints the instructions retired by 2048 checked switches under `-icount` (the benchmark of the switch: 327,681 on QEMU 10.1, 160 a switch with the loops around it). Two things the emulator does not do are not asserted: a shadow-stack instruction faulting on an ordinary writable page (QEMU 10.1 faults only on a read-only one), and the exact sepc of an `sspopchk` mismatch (QEMU reports the start of its translated block). User-mode shadow-stack hand-over through the trap path is still covered only with emulated instructions (`tests/PreemptionProbe`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The rv64 control-flow code had never run on anything implementing it: the build's QEMU (6.2) has neither extension, and the stock firmware of QEMU 10.1 (OpenSBI 1.5.1) enables neither for supervisor mode, so the probe has to bring its own firmware. Naming what the emulator cannot show keeps the result from claiming more than was seen. x64 CET stays unexecuted: no QEMU release emulates it under TCG and the build machine's processor lacks it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2452, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
