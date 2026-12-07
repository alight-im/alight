import DocKit

/// DocKit conversion of `FZ-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-015 — The update harness judges tarwin-update with its own reading of the train manifest and…", path: "tarwin/decisions/fz/fz-015-the-update-harness-judges-tarwin-update-with-its-9a9dd04e")
enum DecisionFZ015TheUpdateHarnessJudgesTarwinUpdate9A9DD04E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The update harness judges `tarwin-update` with its own reading of the train manifest and the system image delta, its own SHA-256, its own TRFS anchor reader and its own FAT16 builder and reader for the EFI system partition, and owns every store, the key chain, the transport and the media. Power loss is modelled as: a write is durable once a flush completed, and at a cut any subset of the unflushed writes reaches the medium, each whole. After a cut the harness requires the old or the new snapshot whole, the target slot's old boot set, the new one or none and never an archive beside another train's signature, the running slot's set and an unrelated file unchanged, an armed slot only over both new, and one undisturbed retry to install. A surviving anchor of the new snapshot must find every sector of the delta durable. A refused download step may restart from offset zero; otherwise each read must resume at the bytes held. A transport that offers more bytes than the manifest names is not a refusal. A FAT volume whose structure was changed has no integrity of its own, so there the harness requires only bounded work inside the media and that what is served is what the volume's own structure names.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 29.1 and 33 give the order of installation and what must hold before a slot is armed, but not the device's write ordering under power loss or how a download resumes after a refusal. Whole-sector subsets are the weakest model a block device with a volatile cache guarantees, so an installer that holds under it holds under any stricter device; torn sectors are left to the anchor hash, which the tampered-volume cases cover.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2417, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
