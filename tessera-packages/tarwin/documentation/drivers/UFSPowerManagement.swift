import DocKit

/// Conceptual driver-contract documentation for UFS device and link power.
///
/// This page explains why Tarwin treats UFS power state as owned hardware
/// evidence, how device power modes compose with UniPro Hibern8, and which
/// failures must close the storage transport rather than be retried blindly.
@DocPage(title: "UFS power management", path: "tarwin/drivers/ufs-power")
enum UFSPowerManagement {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        UFS power control crosses two different ownership domains. The storage device has a SCSI-visible power condition, selected with START STOP UNIT on the device well-known logical unit. The UniPro link beneath it has M-PHY and PA power state, including Hibern8 and asynchronous power-mode reconfiguration. Neither domain may infer the other: a device that has entered sleep is not proof that the link is in Hibern8, and a link that has resumed is not proof that the device is active.
        """#)

        DocText("Evidence, not cached intent").docHeading(1).tocID("evidence")

        DocText(#"""
        Tarwin's driver does not treat a write to a power register as a power transition. START STOP UNIT is issued with IMMED clear, so a good response is positive evidence that the device transition completed. Hibern8 entry and exit are complete only after both UIC command completion and the final UHES or UHXS effect. PA power-mode reconfiguration likewise waits for the final power-mode effect and then requires PWR_LOCAL in the host power-mode-change status. A command-acceptance bit by itself is only the beginning of the transition.
        """#)

        DocText(#"""
        This distinction matters for DMA and restart ownership. If the driver returned success after local acceptance, the block layer could admit new I/O while the link was still changing gears or disappearing into Hibern8. Conversely, an architectural UIC refusal is exact pre-change evidence: the previous mode remains usable. A timeout or terminal power-mode status is different. The transition may still be in flight, so the transport closes rather than guessing which link mode owns the next byte.
        """#)

        DocText("Suspend and resume order").docHeading(1).tocID("ordering")

        DocText(#"""
        Suspend is ordered device-first, link-second. All block completions must first be polled out of the driver; power control never runs behind live DMA ownership. START STOP UNIT then moves the device to sleep, power-down or deep-sleep. Only after that synchronous success may the driver enter Hibern8. Resume is the reverse: the link leaves Hibern8 and reaches its final active effect before START STOP UNIT returns the device to active mode.
        """#)

        DocText(#"""
        If the Hibern8 half of suspend fails after the device transition succeeded, the driver does not hide that partial machine state or pretend rollback is atomic. The link is still active and the caller can resume the device explicitly. This is not a workaround: it is the only honest representation of two independently acknowledged hardware transitions.
        """#)

        DocText("Hibern8 admission").docHeading(1).tocID("hibern8")

        DocText(#"""
        While the driver has positive Hibern8 evidence, ordinary UTP submission refuses before touching memory or ringing a doorbell. Automatic Hibern8 is no exception. Controller support is proven from CAP, the AHIT count and decimal scale are encoded exactly, and the register is read back. Automatic entry or exit interrupt evidence is folded into the serialized link state before the next poll or submission. Simultaneous entry and exit evidence is ambiguous ordering evidence and closes the transport; picking the newer bit by intuition would be inventing state.
        """#)

        DocText(#"""
        The legacy single-doorbell transport also shapes the API. Synchronous query and SCSI control exchanges cannot be demultiplexed from unrelated outstanding slot completions, so device-power operations are admitted only when the driver's block tokens are empty. This is narrower than the theoretical UFS wire, but exact for this controller implementation.
        """#)

        DocText("PA power-mode reconfiguration").docHeading(1).tocID("pa-power")

        DocText(#"""
        A link power mode is a complete configuration, not a gear number. Receive and transmit gears, active lane counts, termination, high-speed series and the UniPro timeout attributes are all part of one change. The driver writes those configuration attributes first; they do not affect the live link until the final DME_SET of PA_PWRMODE. The mode value carries receive power in its high nibble and transmit power in its low nibble.
        """#)

        DocText(#"""
        Capability probing follows endpoint ownership. The local PA_MAXRXHSGEAR or PA_MAXRXPWMGEAR limits host reception. Host transmission is limited by the peer's receive capability, so the driver uses DME_PEER_GET for that direction. Asymmetric connected lane counts are malformed link evidence rather than a mode the driver may repair. PWM and high-speed gear ranges are validated separately, and a high-speed series is required exactly when either direction uses a high-speed mode.
        """#)

        DocText("Fatal-fault recovery").docHeading(1).tocID("recovery")

        DocText(#"""
        Recovery is an ownership protocol before it is a reset sequence. The controller keeps a copied ring record for every accepted block request and the order in which those requests first reached a doorbell. Independent UFS slots may complete out of order, but replay order is publication order. Completed requests leave the journal only through their keyed completion; an error never frees one.
        """#)

        DocText(#"""
        After a fatal fault the driver does not infer that old slots are idle merely because it stopped trusting them. UTRLCLR is written while the transfer list is running, using the architecture's inverted bit form: zero selects the slot to clear. The hardware must drop each selected doorbell bit immediately. Only that positive fall ends hardware DMA ownership. The controller then stops the list, clears stale completion evidence, disables and re-enables the host controller, requires the old fatal interrupt bits to be absent, raises a fresh link and republishes the journal in order.
        """#)

        DocText(#"""
        Replaying storage is not arbitrary reexecution. Tarwin admits a block request only as an idempotent logical-block operation: reads and flushes may be repeated, a write carries the same bytes to the same blocks, and repeated UNMAP or WRITE SAME converges to the same range state. The flush barrier also means a live flush cannot have younger live requests behind it. If replay stops partway, ordinary submission and polling remain closed. A retry begins by positively clearing that partial generation; it does not continue from a guessed frontier or forget the older writes.
        """#)

        DocText(#"""
        This is the driver-local half of section 19.6. DeviceKit and the kernel still own process restart, MMIO revocation, DMA pin retention and the restart budget. The UFS package supplies the hardware drain and ordered replay machinery those layers need; it does not pretend a user-space object can revoke its own dead process's mappings.
        """#)

        DocText("Present evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The package tests exercise the wire encodings, completion ordering, refusal boundaries, Hibern8 admission, automatic-entry evidence, exact AHIT programming, endpoint-direction probing, power-mode attribute sequencing, positive UTRLCLR ownership transfer and eight-slot ordered recovery replay against a register-level controller model. They are behavioral and parity evidence for the driver contract. They are not yet physical-flash power-loss evidence, interrupt-driven runtime power management, a DeviceKit process restart, or a booted Tarwin suspend cycle; those remain integration and acceptance obligations.
        """#)
    }
}
