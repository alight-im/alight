import DocKit

/// DocKit conversion of `AH-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-078 — A hosted platform device behind one power domain is controlled by…", path: "tarwin/decisions/ah/ah-078-a-hosted-platform-device-behind-one-power-domain-71b46ce0")
enum DecisionAH078AHostedPlatformDeviceBehindOne71B46CE0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A hosted platform device behind one power domain is controlled by `HostedPlatformDeviceControl` (`tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedDevice/PlatformPowerControl.swift`). It conforms to both `DevicePowerHardware` and `DeviceResetHardware` by translating tarwin-device's primitive accesses into the power controller's domain request and pull-once reset registers. Such a device has no bus power substate of its own: its inventory may name only D0 and D3cold, D3cold is the domain being off, and D1, D2 or D3hot are unsupported rather than silently substituted. Domain completion is real state evidence: requesting power completes only when the hosted rise time has elapsed, while a request for an already-up domain does not restart the rise. The reset line completes synchronously in the hosted model, so no adapter timing loop duplicates tarwin-device's reset controller.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.6 requires power transitions to combine the power domain and bus evidence in a fixed order and platform reset to be a distinct reset kind, but does not prescribe how a hosted board exposes those controls. This narrow adapter lets the kernel package's own power and reset controllers run against the power-domain register hardware rather than a scripted mock. Refusing bus substates the device does not have keeps unsupported firmware inventory fail-closed; treating power removal itself as D3cold follows the spec's definition without pretending a register exists. `HostedPlatformPowerControlTests` covers D0-to-D3cold state loss and refusal to answer, repeated domain-only retries during a real rise, unsupported substates, platform-reset state loss and refusal of function or bus reset, and control cost at 2 and 4,096 independent domains.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2738, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
