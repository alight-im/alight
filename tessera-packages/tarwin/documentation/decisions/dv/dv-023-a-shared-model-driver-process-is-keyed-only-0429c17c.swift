import DocKit

/// DocKit conversion of `DV-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-023 — A shared-model driver process is keyed only by logical driver identity (package and…", path: "tarwin/decisions/dv/dv-023-a-shared-model-driver-process-is-keyed-only-0429c17c")
enum DecisionDV023ASharedModelDriverProcessIs0429C17C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A shared-model driver process is keyed only by logical driver identity (package and driver), not package version; update replacement is a lifecycle transition of that same logical driver. A node may not bind twice without unbind. When a shared process fails, its restart fan-out is exactly every currently bound node in ascending node-identifier order. A process is stopped when its last node leaves; shared nodes leaving earlier only detach.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.6 requires one shared process for every node a driver binds and says a crash restarts all its nodes, but does not define process identity, duplicate binding, fan-out order or empty-process lifetime. Logical-driver identity is the narrowest reading of “one process”; exact current membership and deterministic order make restart behavior reproducible, while stopping at empty membership avoids an unowned process retaining grants.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1131, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
