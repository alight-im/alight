import DocKit

/// DocKit conversion of `VM-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-003 — Bind Android surface routing and service grants to one sandboxed job, authenticated…", path: "tarwin/decisions/vm/vm-003-bind-android-surface-routing-and-service-grants-to-bd4b6890")
enum DecisionVM003BindAndroidSurfaceRoutingAndServiceBD4B6890 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Bind Android surface routing and service grants to one sandboxed job, authenticated app, epoch and host-owned handles.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Android permissions are not host authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 324, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
