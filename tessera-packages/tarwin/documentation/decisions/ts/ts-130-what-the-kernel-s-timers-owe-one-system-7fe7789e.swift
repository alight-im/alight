import DocKit

/// DocKit conversion of `TS-130` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-130 — What the kernel's timers owe one system sleep is folded in one value, SystemSleepTimers…", path: "tarwin/decisions/ts/ts-130-what-the-kernel-s-timers-owe-one-system-7fe7789e")
enum DecisionTS130WhatTheKernelSTimersOwe7FE7789E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        What the kernel's timers owe one system sleep is folded in one value, `SystemSleepTimers` (`tarwin-time/Sources/TarwinTime/SleepTimers.swift`): `include` takes a `OneShotTimers` queue's sleep plan and admission, `includeTimerObjects(nextWakeBoot:monotonicWakeSources:at:)` takes the two words a table of timer objects publishes for a sleep (`TimerTable` and `KernelTimerSpace` of `tarwin-ipc`), and `wake` and `admission` are what `tarwin-power`'s admission takes. A Boot wake source whose window has ended is planned at the present, which the admission blocks on; any armed Monotonic wake source refuses the sleep (TS-088). `TimerWakePlan.atMonotonic(_:at:)` turns a table's Monotonic `nextDeadline` into the plan a running CPU's timer is programmed from. `tarwin-time` names no type of `tarwin-ipc`: the table's two words are passed as values. On the hosted machine `HostedTimekeeper.sleep(authorizedBy:timers:park:afterWake:)` folds under the clock lock, refuses with `monotonicWakeSource`, `wakeOwed` or `wakeUnavailable` without stopping the clocks, converts the plan to the counter value of the machine's wake alarm and hands it to `park`; `afterWake` gives the tables the nanoseconds the clocks were resumed with.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 rule 2 has "Timers marked as wake sources wake the system from sleep; others are deferred while the system sleeps" and section 26.2 has the suspend path take one wake plan, but timer objects live in `tarwin-ipc` and the plan was computed from `OneShotTimers` alone, so a timer object's wake mark reached no alarm. Passing the words rather than depending on `tarwin-ipc` keeps `tarwin-time` below every package that uses it. Folding under the clock lock keeps a UTC step from falling between a UTC queue's plan and the alarm. The table's Boot clock is its Monotonic instants plus the sleeps it was told of, so it is the kernel's Boot clock only if every sleep is reported with the same nanoseconds the clocks got, which is why the report sits in the timekeeper's `afterWake`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2467, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
