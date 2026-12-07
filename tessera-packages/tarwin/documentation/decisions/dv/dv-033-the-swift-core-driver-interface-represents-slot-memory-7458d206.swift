import DocKit

/// DocKit conversion of `DV-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-033 — The Swift core driver interface represents slot, memory, node and family endpoint…", path: "tarwin/decisions/dv/dv-033-the-swift-core-driver-interface-represents-slot-memory-7458d206")
enum DecisionDV033TheSwiftCoreDriverInterfaceRepresents7458D206 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Swift core driver interface represents slot, memory, node and family endpoint references as distinct nonzero opaque handle types. `DeviceKitFamilyType` carries a family's implementation and client types at compile time; the manager still performs every authority check, and a returned endpoint object of the wrong client type is refused as `invalidRequest` rather than used. Swift has no direct representation of Kira's open `DriverError` enum, so the current Driver API's cases are exhaustive in Swift and compatibility for later cases belongs to the manager's versioned wire layer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §§8.2, 9.1 and 9.4 define protocol shapes but not the Swift type mapping demanded by Tarwin's Swift implementation. Distinct nonzero handles prevent cross-object confusion without making raw integers meaningful; retaining manager-side authority is required by §18.1 even where a generic type is compile-time correct. Treating a wrong typed endpoint as invalid is fail-closed behavior for a manager/protocol violation, while a closed Swift enum is the only memory-safe representation available until the versioned interface layer exists.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1141, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
