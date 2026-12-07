import DocKit

/// DocKit conversion of `VM-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-072 — The KVM-hosted machine's virtio RTC composes its UTC and monotonic clocks with alarm…", path: "tarwin/decisions/vm/vm-072-the-kvm-hosted-machine-s-virtio-rtc-composes-ea3ce9a6")
enum DecisionVM072TheKvmHostedMachineSVirtioEA3CE9A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The KVM-hosted machine's virtio RTC composes its UTC and monotonic clocks with alarm support. `setAlarm` reads the clock first: an already reached time is the atomic expired answer, a future time is armed as one host generation, and disable consumes the generation. The host worker re-reads `CLOCK_REALTIME` or `CLOCK_MONOTONIC` for every decision, sleeps with `ppoll` until the nearest deadline or a replacement/stop wakeup, and hands the device lane the armed generation; only the lane's current generation may publish an expiration. Replacement, disable, reset and teardown invalidate that lane generation without waiting for the sleeper, while a UTC backward step that makes lane validation too early re-arms the same generation. This supersedes VM-065's alarm-free hosted composition; counter cross-timestamps remain unsupported, and VM-070's snapshot record continues to serialize only the guest-visible alarm facts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires the precise-time clock and section 24.4 requires complete machine state, but neither says who owns the asynchronous expiration of a virtio RTC alarm. A generation validated on the serialized machine lane is the smallest boundary that makes replacement and teardown exactly-once without sleeping inside a device call. Reading the matching host clock at every decision keeps realtime clock stepping truthful instead of converting UTC permanently to monotonic time; re-arming after a backward step is required because the alarm has not expired in the guest-visible clock standard. Keeping host ownership out of the snapshot record avoids two copies of the same alarm state diverging across migration.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 317, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
