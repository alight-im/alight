import DocKit

/// DocKit conversion of `LT-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-038 — The tests that run LibTessera's Namespace row against the kernel's Node, File and Watch…", path: "tarwin/decisions/lt/lt-038-the-tests-that-run-libtessera-s-namespace-row-08baa7e3")
enum DecisionLT038TheTestsThatRunLibtesseraS08BAA7E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The tests that run LibTessera's Namespace row against the kernel's Node, File and Watch objects are a package of their own, `libtessera/namespace-tests/` (`LibTesseraNamespaceTests`), which depends on `LibTesseraNative` and on `TRFSKernel`. The tests format a TRFS volume in host memory, mount it in the kernel's file space and enter through `dispatchCall` on all three ISAs; calls with more words than an ISA has argument registers have their argument block copied in by `UserCopyProvider`, as a kernel composition does. `Node.setAttributes` is tested as the refusal a TRFS volume answers (it stores neither timestamps nor attribute bits), delivered in the call's completion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec does not say how the conformance tests are packaged. `TRFSKernel` lives in `trfs/kernel` and the IPC kernel package the other LibTessera tests use lives in `tarwin-ipc/kernel`; SwiftPM names a path dependency by its folder, so one graph cannot hold both, and LibTessera owns neither folder. As a dependency, the LibTessera package brings only what its library product needs, so the second package's graph has `trfs/kernel` alone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2210, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
