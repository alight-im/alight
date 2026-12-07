import DocKit

/// DocKit conversion of `LT-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-041 — LibTessera has typed methods for the time service's three train-private calls (bank…", path: "tarwin/decisions/lt/lt-041-libtessera-has-typed-methods-for-the-time-service-46876fae")
enum DecisionLT041LibtesseraHasTypedMethodsForThe46876FAE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTessera has typed methods for the time service's three train-private calls (bank 0x10400; 66560 to 66562), in `libtessera/Sources/LibTesseraNative/ClockService.swift`: `clockStep(_:utc:errorBound:source:)`, `clockSlew(_:by:errorBound:source:)` and `clockLeap(_:_:startingAtBoot:)`. The words are those the kernel's `ClockCalls` decodes: the `Clock` resource handle, then UTC in nanoseconds since 1970 or the signed correction as its bit pattern, the error bound and the source (`ClockSource`: 0 by hand, 1 trusted) for a step and a slew; the kind (`LeapSecondKind`: 0 inserted, 1 deleted) and the start on Boottime for a leap. The library refuses nothing locally: the two enumerations leave no word the kernel would reject, and whether UTC is set, a smear is running or the system is suspending is known only to the kernel, which answers `BadState`. `libtessera/Tests/LibTesseraNativeTests/ClockKernelTests.swift` runs them with `Time.read`, `Time.resolution` and `Time.realtimeDetails` through `dispatchCall` into `TimeCalls`, `TimeDetailsCalls` and `ClockCalls` over `KernelTimeContext` and `KernelClockSpace` (`tarwin-syscall/providers`, `TarwinTimeKernel`), with an application reading the kernel-written page through `TimePage`; the counter and the scheduler's CPU accounts are the test's, and suspend and resume are applied to the clock space directly, since no call carries them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.1 terminates a process whose call instruction lies outside LibTessera's code, so the time service can set the clock only through a LibTessera method, as the Launcher creates processes (LT-029) and a driver reaches its device (LT-030). The calls are not part of LibTessera's public index (section 9.4 keeps them to the holder of `Clock`), so they sit in a file of their own like the other train-private banks. The type is `LeapSecondKind` because `TarwinTime` already has a `LeapSecond`, and a program that imports both would not compile. Until now the Time row was tested against a clock model of the test's; the kernel's own clocks show the page a process reads and the kernel's answer are one computation, including across a step, a slew, a leap and a suspend.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2213, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
