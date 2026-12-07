import DocKit

/// DocKit conversion of `DV-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-021 — Driver-package validation rejects empty or duplicate driver names, empty executables…", path: "tarwin/decisions/dv/dv-021-driver-package-validation-rejects-empty-or-duplicate-68f5c922")
enum DecisionDV021DriverPackageValidationRejectsEmptyOr68F5C922 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driver-package validation rejects empty or duplicate driver names, empty executables, duplicate family names and duplicate firmware paths in addition to the explicitly required kind, driver-profile modules, license, source record, API version and per-driver match dictionaries. GPU and display offerings make the `shared` process model invalid at package validation, not merely at launch. Firmware hash verification uses package-pipeline evidence outside the manifest shape validator.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §7.1 defines these fields as identities and lists but does not state malformed-value handling. Duplicate names or paths would make bootstrap, firmware lookup and status ambiguous, and empty identities cannot name the executable or driver being bound. Because §8.6 says the GPU and display families forbid `shared`, rejecting at packaging prevents an installable package whose first use is guaranteed to fail.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1129, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
