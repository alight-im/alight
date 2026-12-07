import DocKit

/// DocKit conversion of `PD-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-032 — USB link power management is switched on by the USB core at enumeration, after the…", path: "tarwin/decisions/pd/pd-032-usb-link-power-management-is-switched-on-by-9d2af952")
enum DecisionPD032UsbLinkPowerManagementIsSwitched9D2AF952 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        USB link power management is switched on by the USB core at enumeration, after the configuration is set and before the device is published, and never fails an enumeration. The BOS descriptor is read only from a device whose `bcdUSB` is 0x0201 or later; one that is malformed or carries reserved exit latencies is ignored whole. USB 3: the path latencies follow USB 3.2 appendix C.1.5; a state is used only when the device and every hub above it give an exit latency for it and no periodic endpoint of the device is served as often as the path takes to wake. The order is SET_SEL, the slot's Max Exit Latency (Evaluate Context), the port's U1 and U2 timeouts (the path's exit time rounded up to the field's unit), then U1_ENABLE and U2_ENABLE, whose refusal is tolerated. A root port's timeouts are read back, and a state the port did not hold is reported off. USB 2: hardware L1 only, for a device that is not a hub, directly on a root port whose protocol capability has HLC; BESL (the device's baseline, else 4) with the deep value and an L1 timeout where the port has BLC, HIRD from the port's own resume time otherwise; the enable is read back. Link power management is switched off before a device is suspended and on again after it resumes, planned again after `setInterface`, cleared from a root port on removal, and a class driver may switch it off with `setLinkPowerManagement`. `UsbDeviceInfo.linkPower` says what is in force.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md §10.2 item 1 puts link power management in the USB core without a policy. The order is the one USB 3.2 §9.4.12 and xHCI §4.23.5.2 require; timeouts equal to the exit time are the most sleep that still costs a transfer no more than the latency the controller was told to schedule around. Software-requested L1 and L1 below a hub are left out because a hub's upstream link carries every device below it and xHCI gives hardware L1 to root ports only. Reading back is what keeps the report true on controllers (QEMU's among them) that accept the writes and hold nothing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2347, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
