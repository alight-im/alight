import DocKit

/// DocKit conversion of `UP-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-041 — §29.3 step 3's \"DeviceKit quiesces every device\" is SoftRebootDeviceKit in the module…", path: "tarwin/decisions/up/up-041-29-3-step-3-s-devicekit-quiesces-every-8e62fcc0")
enum DecisionUP041293Step3SDevicekit8E62FCC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §29.3 step 3's "DeviceKit quiesces every device" is `SoftRebootDeviceKit` in the module `TarwinUpdateDevices`, the `SoftRebootDevices` of the sequence. A quiesce builds the device power plane (`DevicePowerPlane`) from the kernel's `HardwareRegistry` as it is at that moment and runs the power subsystem's restart transition (`SystemShutdown.shutdown(.restart, …)`) over it: `DeviceSleepDriver` asks the DeviceKit manager, over the kernel's `DeviceManagerLink`, to stop each device with reason `restart`, a device after every device that depends on it, all of them together within the one suspend budget the kernel gives. The transition's platform step asks only whether the registry still is the one the plane was built from; a device that arrived or left meanwhile fails the quiesce (`registryChanged`). A device that refuses or has not answered when that budget ends fails it too (`refused(device:)`), and so does a registry that has no committed snapshot, holds more devices than the storage has room for or gives no valid plane (`noPlane`, nothing asked). On every failure the devices already stopped are resumed, providers first, before `quiesceDevices()` returns false, so `softReboot` returns `fullRebootRequired(.quiesce)` with devices running and the armed slot kept; a device whose resume fails stays recorded and `restoreDevices()` asks again. After a successful quiesce the step asks nothing more: a second quiesce and a restore are refused, because the next call is the jump. All tables are carved from one memory range the caller pins (`SoftRebootQuiesceStorage`, sized by `bytes(devices:dependencies:)`), so the step allocates nothing. `SoftRebootPlatform` and `SoftRebootDevices` (moved to `TarwinUpdate`) admit noncopyable conformers so this state can be the kernel's.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names DeviceKit as what quiesces but not how the kernel asks, in what order, or what a late hot-plug or a refusal means. §26.3 already defines the restart transition, its order and its rollback; using it gives soft reboot the same guarantees instead of a second device walk. A device added during the quiesce would run under the next kernel unquiesced, which the handoff forbids, so it must fail the step. Step 3's failures before the jump end in a full reboot (§29.3), which needs devices running to shut down in order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2127, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
