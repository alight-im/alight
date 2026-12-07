import DocKit

/// DocKit conversion of `QE-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-008 — The harness boots tarboot's UEFI application a second way, configuration secure-uefi…", path: "tarwin/decisions/qe/qe-008-the-harness-boots-tarboot-s-uefi-application-a-207e0dad")
enum DecisionQE008TheHarnessBootsTarbootSUefi207E0DAD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The harness boots tarboot's UEFI application a second way, configuration `secure-uefi`: under an EDK II build with Secure Boot, with a disposable identity made for the run enrolled in a copy of QEMU's variable store as platform key, key exchange key and the only accepted signer, Secure Boot enforcing, and firmware starting tarboot's QEMU platform stand-in (BO-066), which has firmware verify and start the application. The Secure Boot firmware image is named by `SECURE_FIRMWARE_AARCH64`; without it the harness stops without a verdict.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        QEMU's bundled aarch64 EDK II has no Secure Boot, so under it the application always ends at its section 5.2 refusal and the UEFI path of section 6.2 past admission is never exercised. The identity is disposable because nothing a run signs may be acceptable anywhere else; the firmware is the environment's because the tree builds no firmware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2314, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
