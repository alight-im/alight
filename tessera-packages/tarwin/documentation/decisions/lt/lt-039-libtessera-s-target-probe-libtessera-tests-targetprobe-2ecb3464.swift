import DocKit

/// DocKit conversion of `LT-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-039 — LibTessera's target probe (libtessera/Tests/TargetProbe) reads the clocks from the…", path: "tarwin/decisions/lt/lt-039-libtessera-s-target-probe-libtessera-tests-targetprobe-2ecb3464")
enum DecisionLT039LibtesseraSTargetProbeLibtesseraTests2ECB3464 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTessera's target probe (`libtessera/Tests/TargetProbe`) reads the clocks from the unprivileged process through the time page of section 10.4 with the counter of section 17.1. Three things are the probe's own. (1) The page lies in the process's block at image start + 1 MiB (`Published.timePageOffset`), between the image and its stack, not at the A.2 address and not read-only; the kernel half writes it with `TimePageWriter` in a page of kernel memory and copies it whole into the process through the unprivileged copy routines before the process runs, so what is tested is the published content, the counter grant and LibTessera's reader, not the mapping. (2) The kernel half grants the counter to the unprivileged mode itself (`machine.S`: `CNTKCTL_EL1.EL0VCTEN`, `scounteren.TM`, `CR4.TSD` clear), since the shared boot code does not. (3) The frequency comes from `CNTFRQ_EL0` on aarch64, from measuring the time-stamp counter against 20 ms of the interval timer's channel 0 on x64, and on rv64 is the 10 MHz timebase of the QEMU `virt` machine `run.sh` starts, because the boot code keeps no device tree; a wrong frequency would scale both sides alike, so the probe's agreement check (the kernel's answer lies between two page readings) does not depend on it. The kernel half reads the same counter routine (`LibTesseraCounter`) under the same `SystemClocks`. The generation page and a suspended time page are not run on a target.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the page's content and its address (Appendix A.2), but the probe has no memory manager and its boot code (`tarwin-syscall/tests/UserTrapProbe/boot`) maps one block for the process, so the page cannot be a read-only mapping at that address there. The published content, the counter grant and LibTessera's reader do not depend on where the page lies, and they are what the probe tests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2211, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
