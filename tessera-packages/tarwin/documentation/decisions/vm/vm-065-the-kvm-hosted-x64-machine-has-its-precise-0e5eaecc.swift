import DocKit

/// DocKit conversion of `VM-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-065 — The KVM-hosted x64 machine has its precise-time clock in PCI slot 0: a virtio RTC…", path: "tarwin/decisions/vm/vm-065-the-kvm-hosted-x64-machine-has-its-precise-0e5eaecc")
enum DecisionVM065TheKvmHostedX64MachineHas0E5EAECC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The KVM-hosted x64 machine has its precise-time clock in PCI slot 0: a virtio RTC device with two alarm-free clocks, UTC and monotonic, read by tvmm from the hosting kernel's `CLOCK_REALTIME` and `CLOCK_MONOTONIC`. It offers no counter cross-timestamps and no alarm feature in this composition; unsupported requests are refused by the device rather than approximated by the host. The device model's snapshot record covers this alarm-free form (the request queue's position and bus-master state); a clock device constructed with alarm support still has no stopped state, because the host-side alarm generation would otherwise be lost silently.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §24.3's "virtio-pmem, PTP clock" row names precise time but not its clocks, features or placement. The device model already makes alarms and cross-timestamps optional per clock, so the truthful hosted composition is the two physical-time clocks the host can answer exactly. Carrying only the device-visible alarm bits in a snapshot while dropping the host generation that owns expiration would corrupt machine state, so that form remains unsnapshottable until the generation is represented.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2717, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
