import DocKit

/// DocKit conversion of `DV-164` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-164 — DeviceKitManagerRuntime keeps exact nonzero outstanding-request counts indexed by live node.", path: "tarwin/decisions/dv/dv-164-devicekitmanagerruntime-keeps-exact-nonzero-outstanding-a80498e4")
enum DecisionDV164DevicekitmanagerruntimeKeepsExactNonzeroOutstandingA80498E4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceKitManagerRuntime` keeps exact nonzero outstanding-request counts indexed by live node. A removal with requests still outstanding emits exactly one typed DK-0050 `deviceRemovedWithOutstandingRequests` record at Notice in category `lifecycle`, after the supervisor's removal records, attributed to the exact node and stable identity and carrying the in-flight count; the count is forgotten in the same event. Reports for unknown or removed nodes are inert, repeated removal events cannot re-report, and one node's removal does not disturb another's count. `DeviceKitLogPayload.diagnosticCode` binds every diagnostic payload to its exact section 21 code.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit section 21 makes removal with outstanding work a normative diagnostic, but the manager previously had no exact ownership edge relating node removal to the shell's outstanding-request reports. Deriving the record later could misattribute shared-process work, duplicate it across hot-plug churn or grow state with forgotten nodes. Binding the payload codes in the type system prevents a transport from filing a restart, match failure or removal record under the wrong normative code. Tests: `DeviceKitRemovalDiagnostics` exact attribution, exactly-once, inert-report, shared-process and diagnostic-code cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 49, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
