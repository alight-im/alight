import DocKit

/// DocKit conversion of `PN-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-065 — Lockup detection is installed whether or not the platform has usable watchdog hardware.…", path: "tarwin/decisions/pn/pn-065-lockup-detection-is-installed-whether-or-not-the-d87ecefe")
enum DecisionPN065LockupDetectionIsInstalledWhetherOrD87ECEFE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lockup detection is installed whether or not the platform has usable watchdog hardware. `tarwin_watchdog_platform_maximum_timeout` returning zero means the platform has no watchdog at all; a nonzero maximum below the policy's timeout is hardware that cannot protect the machine. In both cases `installWatchdogEntry` still installs the detector, the servicer is absent, `tarwin_watchdog_hardware_present` says so, arming fails, service answers inactive, suspend and resume answer vacuously true (no countdown exists to outlast or restart), and the hardware symbols are never called. The servicer lives in its own region of the entry storage beside the installation header, which holds a plain pointer to it, because a noncopyable servicer cannot sit inside the installation behind an Optional.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2's items are independent MUSTs: item 2's lockup detectors panic a kernel whose CPUs stall, item 1's hardware watchdog resets one that stops scheduling. Coupling them — the entries refused installation when the hardware could not count the policy's timeout, the behavior before this decision — meant a machine with a small or absent watchdog lost lockup detection too, the reverse of the spec's defence in depth. Nothing in §30.2 makes lockup detection conditional on the hardware, and platforms the kernel is brought up on during development (QEMU's virt has no watchdog device) lack the hardware while conforming platforms always have one of the three the spec names.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3036, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
