import DocKit

/// DocKit conversion of `BO-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-085 — tarboot's copy of the kernel loader's image and certificate checks (BO-025) is held…", path: "tarwin/decisions/bo/bo-085-tarboot-s-copy-of-the-kernel-loader-s-ccf8726d")
enum DecisionBO085TarbootSCopyOfTheKernelCCF8726D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tarboot's copy of the kernel loader's image and certificate checks (BO-025) is held equal to `TarwinLoader` by tests: `TarbootTests` takes `tarwin-loader` as a dependency of the test target only and compares the two, over the images of the recorded signed boot set, the loader's own dispatch-set fixture and tarboot's synthetic images and loader records, each with every structural byte damaged in turn. What is compared is what each inspection read (entry, program headers, loader-record tables, every note's extent), train and target note admission, the assigned runtime entries, and the reading of signature envelopes, certificate chains and X.509 certificates. The one accepted difference is BO-033: tarboot refuses a malformed `PT_TLS` or `PT_GNU_RELRO` header at inspection, the loader when it reserves them. The `Tarboot` library itself still does not link the loader.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The copy had fallen behind the loader by three checks (a note program header with an image address, a dispatch set without a featureless member, the `.tirinit` section) with no test to show it, so tarboot admitted two images the kernel would refuse and refused one it would run. A comparison in the tests fails the request that makes the two differ, whichever side changes. Linking `TarwinLoader` into `Tarboot` and deleting the copy would remove the class of error, and the loader now compiles allocation-free for the three targets, but the freestanding builds that compile tarboot by file list (`conformance/check-embedded.sh`, `conformance/e2e/build-guest.sh`, `tarwin-update/tests/SoftRebootProbe/build.sh`, the stage-0 intake) name the copy's folders and build no loader module; until they do, the gate keeps the copy honest.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1772, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
