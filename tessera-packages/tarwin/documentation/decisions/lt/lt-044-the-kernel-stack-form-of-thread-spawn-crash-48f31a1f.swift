import DocKit

/// DocKit conversion of `LT-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-044 — The kernel-stack form of Thread.spawn, Crash.setReporter and System.info are tested on…", path: "tarwin/decisions/lt/lt-044-the-kernel-stack-form-of-thread-spawn-crash-48f31a1f")
enum DecisionLT044TheKernelStackFormOfThread48F31A1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel-stack form of `Thread.spawn`, `Crash.setReporter` and `System.info` are tested on the kernel's task context (`KernelTaskContext` behind `ThreadSpawnCalls`, `CrashReporterCalls` and `SystemInfoCalls`) in `libtessera/Tests/LibTesseraNativeTests/TaskServicesKernelTests.swift`. The thread object, its admission to the job, the handle, the reporter's registration, the exception route and the published page are the kernel's; the test supplies only what lies outside that context: where the memory manager puts a thread's guard, stack and control block, the fault that raises an exception, the channel package that would write the report, and the boot code that publishes the system information.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34 counts a section implemented when its tests pass against the kernel, and a test over a stand-in for the provider would pass whatever the kernel did. The specification does not say which parts a library test may supply itself, so the line is drawn at the context's own machine protocol: everything behind it is the kernel's code.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2216, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
