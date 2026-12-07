import DocKit

/// DocKit conversion of `AC-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-007 — Hosted suite evidence treats every skipped test as not verified, Metal entries require…", path: "tarwin/decisions/ac/ac-007-hosted-suite-evidence-treats-every-skipped-test-as-1ebe7391")
enum DecisionAC007HostedSuiteEvidenceTreatsEverySkipped1EBE7391 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted suite evidence treats every skipped test as not verified, Metal entries require a runtime Metal device rather than merely a macOS SDK, the QEMU matrix discovers `nice` and `sh` through `PATH` and runs each emulator diagnostic under `nice -n 10`, the guest/storage/Metal convenience scripts wrap every emulator diagnostic the same way, the freestanding compile gate invokes every compiler through `nice -n 10`, and the hosted end-to-end check uses filtered `-j 2` SwiftPM invocations under the same priority cap. Hosted and emulator child processes run in their own POSIX process groups, so a timeout terminates shell, compiler, test and emulator descendants together rather than only the direct child. Missing a required tool or device is a not-verified infrastructure result or gate failure, never a pass or an unprioritized run.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A skipped assertion is no evidence for the normative behavior it names, so treating it as a pass would silently weaken section 34. Shared build machines require priority-capped emulator and compiler work; looking up tools through `PATH` preserves portability without hard-coding one machine layout. Process-group termination is required because a timed-out runner must not leave compiler, test or QEMU grandchildren consuming the machine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 486, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
