import DocKit

/// DocKit conversion of `TS-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-128 — HostedTimekeeper.sleep(authorizedBy:park:afterWake:) is the one place the hosted clocks…", path: "tarwin/decisions/ts/ts-128-hostedtimekeeper-sleep-authorizedby-park-afterwake-is-the-776db6db")
enum DecisionTS128HostedtimekeeperSleepAuthorizedbyParkAfterwakeIs776DB6DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedTimekeeper.sleep(authorizedBy:park:afterWake:)` is the one place the hosted clocks learn of a system sleep: it publishes `.suspend`, runs the caller's `park` (the suspending CPU's suspended idle), and on return publishes `.resume(sleptNS:)` with the time the counter covered meanwhile, then gives the new clocks and the nanoseconds slept to `afterWake` for the timer tables. The hosted counter counts through a suspend (AH-022), so it is the measure of the sleep; a machine whose counter stops takes the figure from its wake hardware instead. The package depends on `tarwin-time` and `tarwin-arch-hosted` only: the power package's suspend platform calls `sleep` around its own `parkBootCPU`, not the reverse.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 distinguishes `Monotonic` from `Boot` only by the sleep, and the suspend path of section 26.2 told no clock (the gap the audit records). Measuring the sleep where the clocks are stopped and started brackets exactly the interval `Monotonic` loses, whatever the park does. Keeping the dependency pointing from power to time follows the lock and layer order: the clocks are below the policy that decides to sleep.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2465, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
