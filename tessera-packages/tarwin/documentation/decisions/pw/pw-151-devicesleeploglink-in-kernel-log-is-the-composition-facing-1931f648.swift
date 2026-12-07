import DocKit

/// DocKit conversion of `PW-151` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-151 — DeviceSleepLogLink in kernel-log is the composition-facing join for a device-power…", path: "tarwin/decisions/pw/pw-151-devicesleeploglink-in-kernel-log-is-the-composition-facing-1931f648")
enum DecisionPW151DevicesleeploglinkInKernelLogIsThe1931F648 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceSleepLogLink` in `kernel-log` is the composition-facing join for a device-power request whose manager answer passes its deadline. It wraps the composition's `DeviceManagerLink`, writes the §28.1 `deviceUnanswered` entry from the exact request before forwarding the same `unanswered` invocation to the DeviceKit supervisor link, and keeps ordinary posts, replies and clock reads unchanged. The wrapper samples the composition-provided Monotonic clock only after the log-list fast path says the entry is recorded; a filtered entry still forwards without reading that clock, and a full or busy log never delays supervision. `DeviceSleepLogClock` keeps that timestamp distinct from the link's Boot-time device deadlines. `DeviceSleepRequest` now has the public initializer its wire-record shape already implied, letting composition tests and adapters construct requests exactly rather than reaching into driver internals.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-069 made unanswered devices kernel-log events and PW-051 made `DeviceManagerLink.unanswered` the exact timeout notification, but nothing joined the two. Every composition copying the report into its link could log the wrong direction or device, log before knowing whether the entry was recorded, stamp a Monotonic record with the Boot clock used for device deadlines, pay a clock read on the disabled fast path, or forget the event entirely because supervision still worked. One adapter at the existing serialized boundary preserves the layering: tarwin-power owns the request state machine, DeviceKit owns supervision, and kernel-log owns observability.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 99, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
