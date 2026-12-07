import DocKit

/// DocKit conversion of `UP-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-050 — One function acts on what an installation and a soft reboot report (§29.2, §29.3: \"A…", path: "tarwin/decisions/up/up-050-one-function-acts-on-what-an-installation-and-bd0c40c5")
enum DecisionUP050OneFunctionActsOnWhatAnBD0C40C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One function acts on what an installation and a soft reboot report (§29.2, §29.3: "A full reboot through firmware happens when the train updates firmware or `tarboot`"; until now `fullRebootRequired`, `resetRequired`, `.installed(…, .fullReboot)` and `.rebootRequired` were outcomes nothing acted on). `switchToInstalledTrain` in `TarwinUpdate` takes the `TrainUpdateOutcome` of the installation and a `TrainSwitchPlatform`, which is `SoftRebootPlatform` plus the two ways a machine leaves its kernel through firmware: `restartThroughFirmware()`, the shutdown in order (DeviceKit stops every device as for a restart, every process stops, the machine restarts), and `resetMachine()`, the reset of the machine as it stands. A train whose path is the soft reboot is entered by `softReboot`. A train that updates firmware or `tarboot`, or one on a system without soft reboot, restarts through firmware after applications were given the same termination event and budget as §29.3 step 1 gives them (the spec states the save-state step only for the soft reboot; a restart that discards unsaved state for one kind of train and not the other would make the train's contents visible to the user as data loss), and only when the budget is not zero and the slot is still armed, so nothing is asked of applications for a restart that would not boot the train. A soft reboot that ends `fullRebootRequired` restarts through firmware; one that ends `resetRequired` is reset. A soft reboot aborted because the boot set could not be loaded into reserved memory also restarts through firmware: applications have already terminated, the slot is armed, and `tarboot` reads the boot set from the ESP itself. Every other abort leaves the system running, because `tarboot` would refuse the same slot for the same reason (signature, rollback, kernel image) and the restart would only spend its tries. When the restart in order is refused (a driver will not let its device go), the outcome depends on whether the measurement log may describe software that does not run (PCR 12 extended by the failed soft reboot, UP-011; PCR 11 extended by a live activation that did not mount, UP-021): if it may, the machine is reset, since only a pass through firmware ends that state (§6.4.3); if not, everything runs again and the switch reports `.stayed(.restartRefused)` with the train left armed for the next boot. A restart that was refused and left a device or process stopped is reset in both cases. The Power resource and its policy (§9.4) belong to the Power service, which is the caller of this function on a device; the function takes the platform's two operations rather than a Power authority so that `TarwinUpdate` stays free of IPC and object dependencies. `HostedSoftRebootPlatform` conforms with the hosted machine's warm reset, which keeps reserved memory and slot state as firmware's warm restart does.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The audit after UP-049: nothing outside the tests called `softReboot`, and nothing acted on `fullRebootRequired` or `resetRequired`, so each caller to come would have decided for itself whether a system whose measurements are ahead of what runs may go on after a refused restart. Restarting through firmware on every abort would spend the slot's tries on a boot set `tarboot` refuses for the same reason. Resetting at once whenever a soft reboot fails would skip the stop of devices in order that UP-048's undo makes possible again. Going through the Power policy inside this package was rejected because the update service does not hold the Power resource (§9.4).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2136, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
