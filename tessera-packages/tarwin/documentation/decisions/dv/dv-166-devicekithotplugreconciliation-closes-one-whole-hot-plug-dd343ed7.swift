import DocKit

/// DocKit conversion of `DV-166` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-166 — DeviceKitHotplugReconciliation closes one whole hot-plug batch across the asynchronous removal boundary.", path: "tarwin/decisions/dv/dv-166-devicekithotplugreconciliation-closes-one-whole-hot-plug-dd343ed7")
enum DecisionDV166DevicekithotplugreconciliationClosesOneWholeHotPlugDD343ED7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceKitHotplugReconciliation` closes one whole hot-plug batch across the asynchronous removal boundary. An unfinished removal batch makes registry publication inert; the final driver answer is one serialized event that retires supervision, applies the DeviceRoot mirror plan, installs each committed addition's stable-identity override policy before its first match and only then emits parent-first probe actions. A merged batch orders removal retirement before addition probes; an immediate addition-only revision publishes at start because its barrier already exists. A malformed policy snapshot fails closed before any addition mutation while already-removed hardware still leaves the registry, and partial registry application is explicit retryable evidence rather than hidden completion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Hot-plug removal, registry publication, stable-identity policy and probe are one machine-consistency boundary: publishing an addition before its policy or probing it before removed hardware has retired can make two generations of the same machine visible at once. Conversely, hiding a partial application or blocking removal behind malformed addition policy would violate removal's priority. The serialized barrier keeps ordering exact while leaving process transport, DeviceRoot transport and external snapshot maintenance to the shell. Tests: `DeviceKitHotplug` behavior, deterministic ordering, malformed-policy and retry cases, and publication cost beside unrelated supervised devices.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 16, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
