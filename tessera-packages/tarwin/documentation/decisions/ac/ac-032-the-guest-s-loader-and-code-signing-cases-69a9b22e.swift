import DocKit

/// DocKit conversion of `AC-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-032 — The guest's Loader and code signing cases judge one signed image carried as data: the…", path: "tarwin/decisions/ac/ac-032-the-guest-s-loader-and-code-signing-cases-69a9b22e")
enum DecisionAC032TheGuestSLoaderAndCode69A9B22E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's Loader and code signing cases judge one signed image carried as data: the signed initial process of the loader's interoperability boot set, extracted at build time by the loader package's own host program and linked in beside the root certificate of its chain, which the cases pin as the only trust anchor. It is an aarch64 image, and x64 and rv64 run the same admission over it; `loader.relocations` alone uses each machine's own form, over a loader-record directory the case writes. On aarch64 the instruction key A is installed and enabled only around the single PACIA or AUTIA instruction. A page-in is the loader's verification of a frame the case owns.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §34.1 requires image and page integrity, expiry, revocation and train/target refusals on all three instruction sets, but main has signed fixtures for aarch64 only and no process or pager boots under the suite executor. Tampering with authentic signed bytes on each machine proves the admission code as compiled for that instruction set; a signed image of each machine's own target remains unmet and the README says so. Carrying the loader's own archive keeps one fixture with one signing procedure. Keeping the key off outside the one instruction leaves the rest of the guest, compiled without pointer authentication, unaffected.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2236, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
