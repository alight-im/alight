import DocKit

/// DocKit conversion of `PN-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-041 — The rv64 live probe runs in supervisor mode on QEMU's virt, over a machine-mode shim in…", path: "tarwin/decisions/pn/pn-041-the-rv64-live-probe-runs-in-supervisor-mode-838f3d9c")
enum DecisionPN041TheRv64LiveProbeRunsIn838F3D9C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 live probe runs in supervisor mode on QEMU's `virt`, over a machine-mode shim in its own image that QEMU loads as the firmware. The shim keeps three things: the timer (the supervisor sets a deadline with an environment call and gets a supervisor timer interrupt when it passes), the inter-hart interrupt, and the forced stop. A stop is posted as a bit in the target hart's request word followed by its machine software interrupt. The stop request becomes a supervisor software interrupt, which the supervisor can mask; the forced stop is entered as a supervisor trap by the shim itself, with a cause from the range left to the platform, whether or not the supervisor has its interrupts enabled. The watchdog is a 6300ESB PCI device, placed by the probe and driven by `ChipsetWatchdog` through a Watchdog Action Table the probe writes (unlock sequence, both stage preloads, reload, the lock register's enable bit, the reload register's timeout bit as the previous boot's indication). The table states 2 ms a count; the device counts 2^15 periods of QEMU's 30 ns PCI clock, 1.96608 ms, and resets when the second stage runs out, so the machine states when its reset comes (`watchdogResetNanoseconds`) and the last boot checks that time. The table defines no running-state query, since the device does not read the lock register back. Harts waiting to be released wait for an interrupt instead of spinning.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 item 2 allows pseudo-NMIs, and RISC-V has no architectural NMI a kernel can send: a supervisor that masks its interrupts can only be stopped from machine mode, which is where a real kernel's forced stop would come from as well (firmware or the resumable-NMI extension). Machine-mode interrupts cannot be masked from supervisor mode, so a machine software interrupt reaches a hart in any supervisor state, and the request word tells the two stops apart. The 6300ESB is the one watchdog QEMU's `virt` can carry, and a table lets the driver that x64 uses run unchanged (PN-025, PN-040). A stated period that is longer than the real one makes the reset earlier than asked by under 2%, well inside the service interval's margin; stating the shorter truth is not possible in a table whose period is whole milliseconds. Under instruction counting a spinning hart's instructions are machine time, which made the time from reset to the probe's first reading vary by seconds.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2805, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
