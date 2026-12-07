import DocKit

/// DocKit conversion of `LT-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-040 — The performance-session tests (libtessera/Tests/LibTesseraNativeTests/PerformanceSession…", path: "tarwin/decisions/lt/lt-040-the-performance-session-tests-libtessera-tests-b3d99c7e")
enum DecisionLT040ThePerformanceSessionTestsLibtesseraTestsB3D99C7E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The performance-session tests (`libtessera/Tests/LibTesseraNativeTests/PerformanceSessionKernelTests.swift`) enter through `dispatchCall` into the kernel's own provider for the four calls, `PerformanceSessionCalls` over `KernelCounterContext` and `KernelCounterSpace` (`tarwin-trace/counters/session-kernel`), with the kernel's handle calls, object space, task space and sealed resource directory; the decoding the tests carried while no provider existed (LT-034) is removed. A target process is one of the task space's; a thread object is a header the test owns. Each CPU's counter unit, the context switch and the timer tick are the test's. The tests assert the error each refusal carries. The comment on `performanceSessionCreate` now says a session sent to another process is refused there with `AccessDenied`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The provider's words are the ones LT-034 chose, so the library needed no change; running against it shows that rather than assuming it. With the kernel's objects the tests also reach what the stand-in could not: `Read` for a read and `Write` for a start or stop, a transferred handle refused for anyone but the creator (OB-010) while still keeping the session alive, both CPUs' counts collected by a stop, and a full session pool refusing with `TooManyHandles` until a closed session's storage is reclaimed. The comment had said a transferred session "counts nothing"; the kernel refuses the call. `Probe.attach` still has no provider, so its test decoding stays (LT-035).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2212, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
