import DocKit

/// DocKit conversion of `VM-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-029 — tvmm's PTP/precise-time device is the virtio RTC clock device (device ID 17), not a…", path: "tarwin/decisions/vm/vm-029-tvmm-s-ptp-precise-time-device-is-the-d92c9790")
enum DecisionVM029TvmmSPtpPreciseTimeDeviceD92C9790 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm's PTP/precise-time device is the virtio RTC clock device (device ID 17), not a private paravirtual clock. The composed profile is bounded to eight dense clocks and only UTC and monotonic physical clocks, because those are the time standards tvmm's host clock service can implement without inventing leap-second or TAI behavior; UTC/MONOTONIC report smearing variant zero. Cross-timestamping admits only the standardized Arm CNTVCT and x86 TSC counter identifiers, at most once per clock. Requests validate exact fixed wire shapes and reserved bytes, copy at most the architectural 24-byte request/response prefix, ignore excess buffer space without reading it, report EOPNOTSUPP/ENODEV/EINVAL/EIO exactly, and never execute a request whose architectural response cannot be represented. Alarm support is optional per clock and the feature is offered only when one exists. Alarm replacement is one atomic host operation whose answer must agree with the requested enablement; failure or an incoherent answer commits nothing. tvmm does not retain alarms across reset. An already-expired accepted alarm becomes pending synchronously, stale host callbacks are accepted only while the same enabled alarm time has been reached, an undersized alarmq buffer is driver-contract corruption, and a valid posted alarmq buffer remains device-owned while no expiration is pending rather than being consumed empty.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires a PTP clock but does not name its device protocol or clock/alarm profile. The virtio RTC device is the virtio precise-time clock contract and supplies the cross-timestamp mechanism used by PTP-style guest synchronization; inventing another channel would fragment the Linux and Android device surface. Restricting clocks and counters to semantics the host can truthfully provide is required because a leap-smearing or TAI label without the corresponding time standard would be a hardcoded success, not a clock. Bounded dense metadata keeps lookup cost independent of machine history. Atomic host alarm replacement is the narrow boundary needed to avoid a split state in which software believes an alarm is enabled while no host timer owns it, and retaining valid buffers until expiration preserves exactly-once notification ownership without requiring a second guest kick.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1634, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
