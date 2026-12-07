import DocKit

/// DocKit conversion of `AC-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-044 — The guest's System calls cases also compose the time calls and the clock calls…", path: "tarwin/decisions/ac/ac-044-the-guest-s-system-calls-cases-also-compose-ac661316")
enum DecisionAC044TheGuestSSystemCallsCasesAC661316 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's System calls cases also compose the time calls and the clock calls (`TimeCalls`, `TimeDetailsCalls`, `ClockCalls`) over `KernelTimeContext` and a `KernelClockSpace`. The image's kernel registers the `Clock` and `Power` resources and seals the directory, as at the end of boot; a scenario's process receives a resource handle by direct installation in its handle table, standing for the boot path's hand-over, because no call creates a resource handle. The clocks start at counter zero without UTC and, except in the resolution scenario (24 MHz), at one tick a nanosecond, so the Monotonic clock of `Time.read` is the clock the image's waits and timers already read. Suspend and resume in the `Time.read` scenario are the clock space's own updates under the `Power` resource, since the power path's calls are not composed. The image has no timer on a UTC deadline, so its machine's `clocksChanged` records the UTC already published at each notification and the scenarios read that back.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 9.4, 17.1 and 34.1 say what the calls do and who may make them, not how a conformance image without a boot path, a time service or a power path obtains the resource or the sleep. Using the real directory, clock space and providers keeps the authorization and clock arithmetic under test the kernel's own; only the hand-over and the machine's counter are the image's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2245, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
