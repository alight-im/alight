import DocKit

/// DocKit conversion of `EX-146` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-146 — Process creation is two Tarwin-only calls in a private bank at 0x10200…", path: "tarwin/decisions/ex/ex-146-process-creation-is-two-tarwin-only-calls-in-d0751f74")
enum DecisionEX146ProcessCreationIsTwoTarwinOnlyD0751F74 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process creation is two Tarwin-only calls in a private bank at 0x10200: `Process.create(launch, job, options)` and `Process.start(process)`. `launch` must be the registered `Launch` resource, proved by object identity through the `ResourceDirectory` bound with `KernelTaskSpace.bind(resources:)` (no directory bound: `AccessDenied`); `job` needs `Manage`, the executable node `Read | Execute`, the bootstrap channel `Transfer`. `options` is 64 bytes: executable @0, bootstrap @8, appId @16, team @24, entitlements @32, stackSize @40, signingSource u32 @48, flags u32 @52 (bit 0 developer mode, bit 1 main process), reserved @56 zero. It returns the process handle (`Wait | Inspect | Manage | Duplicate | Transfer`) and the process identifier. The process holds the requested entitlements that its executable declares; its main thread is admitted and not started until `Process.start`, which is `BadState` for a process the Launcher did not create or one already started. A new bank keeps every existing private number.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.2 gives the Launcher service process creation "with its `Launch` resource" and no call existed: `Process.launch` (16-libtessera.md) is the application's request to the Launcher, not the Launcher's own operation. Creation and start are separate because the Launcher writes the Startup message to the bootstrap channel between them (LibTessera.md section 11.4). `Transfer` on the returned handle lets the Launcher hand it to the parent (rule 2), which receives it without `Transfer` as 16-libtessera.md states. Appending to the first bank would renumber `Service.receive` onward.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 936, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
