import DocKit

/// DocKit conversion of `EX-195` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-195 — KernelResourceSpace.createAndInstallBootSet is the boot distribution operation of…", path: "tarwin/decisions/ex/ex-195-kernelresourcespace-createandinstallbootset-is-the-boot-b1e5ace1")
enum DecisionEX195KernelresourcespaceCreateandinstallbootsetIsTheBootB1E5ACE1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelResourceSpace.createAndInstallBootSet` is the boot distribution operation of EX-194: it creates all ten resources, installs one closeable `Transfer | Inspect` handle for each in the first process's table, drops the kernel creator references and seals the directory. The output handle at a resource kind's ordinal is that kind's object. Table capacity is checked before any singleton is spent. A creation or installation failure destroys and unregisters every object the operation made, but fixed slots stay spent; destruction retirement is accepted only for a spent slot whose directory registration still names that exact never-reused koid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.4 requires not only creation but delivery of the resources to `tessera.init`. One bounded operation makes the ten publications atomic from the boot process's point of view without allocation or a scan whose cost depends on other objects. The ordinal output order is boot wiring, not user-visible authority: the capability handle remains the authority. Preflighting capacity distinguishes a correctable table-sizing mistake from a boot failure, while never reusing a spent slot prevents a later object from inheriting a failed resource's authority. Requiring the live exact registration in `retire` prevents a pointer into never-published or already-dead fixed storage from masquerading as the singleton's destruction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 985, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
