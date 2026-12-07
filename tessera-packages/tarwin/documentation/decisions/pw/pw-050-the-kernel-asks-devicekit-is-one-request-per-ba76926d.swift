import DocKit

/// DocKit conversion of `PW-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-050 — \"The kernel asks DeviceKit\" is one request per device to the DeviceKit manager…", path: "tarwin/decisions/pw/pw-050-the-kernel-asks-devicekit-is-one-request-per-ba76926d")
enum DecisionPW050TheKernelAsksDevicekitIsOneBA76926D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        "The kernel asks DeviceKit" is one request per device to the DeviceKit manager, carrying an identifier never reused, the device's registry identifier, suspend or resume, the reason (suspend-to-idle, connected standby, power off, restart) and a Boot-clock deadline; the manager answers done or refused with the same identifier (`DeviceSleepRequests`). An answer whose identifier is not the device's outstanding request is ignored. The composition carries requests over the manager's `DeviceRoot` through `DeviceManagerLink`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.3 and DeviceKit.md section 16.3 give the order and no message. An identifier that is never reused is what lets a late answer to a withdrawn request be told from the answer to the next one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1834, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
