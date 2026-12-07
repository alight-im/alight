import DocKit

/// DocKit conversion of `QE-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-005 — The harness boots the composed kernel (tessera/build/tarwin-kernel) three ways and…", path: "tarwin/decisions/qe/qe-005-the-harness-boots-the-composed-kernel-tessera-build-b8ae52be")
enum DecisionQE005TheHarnessBootsTheComposedKernelB8AE52BE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The harness boots the composed kernel (`tessera/build/tarwin-kernel`) three ways and records each: entered directly as tarboot hands it over (`staged-kernel`, all three architectures), through tarboot's raw payload (`soc-chain`) and through tarboot's UEFI application (`tarboot-uefi`), each with its owner's runner. The boot set around the kernel is complete in members; the members the tree does not build as boot-set images (init, the DeviceKit manager, LibTessera, the storage driver) are tarboot's stand-in image and the system image member is a hash, and the README says so.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.2 is one chain from slot selection to kernel entry; only a boot through tarboot exercises authentication, measurement and placement of the real kernel. Using the owners' runners keeps the harness from redefining either side.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2311, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
