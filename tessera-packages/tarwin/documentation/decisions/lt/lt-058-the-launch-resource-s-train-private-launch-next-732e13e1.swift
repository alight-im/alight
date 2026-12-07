import DocKit

/// DocKit conversion of `LT-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-058 — The Launch resource's train-private Launch.next and Launch.complete are exposed from…", path: "tarwin/decisions/lt/lt-058-the-launch-resource-s-train-private-launch-next-732e13e1")
enum DecisionLT058TheLaunchResourceSTrainPrivate732E13E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Launch resource's train-private `Launch.next` and `Launch.complete` are exposed from `LibTesseraNative` beside the Launcher's process-creation calls. `launchNext` takes a caller-owned buffer of the kernel's maximum request size and answers a strict `LaunchRequest` view of exactly the bytes the kernel wrote: the name and startup entries borrow that buffer, entry handles are the names they received in the Launcher's table, and inconsistent counts or lengths are `InvalidArgument` before any entry is read. `launchComplete` validates locally the shape EX-182 makes impossible (a successful answer needs both child handles, a failed one neither), while the kernel remains the authority for the resource, request identity and handle transfer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 11.2 and 11.3 require the Launcher to take and answer launch requests but do not define LibTessera's Swift shape. Borrowing the caller's output buffer preserves the profile's no-copy/no-allocation rule; strict decoding keeps a kernel bug or malformed test double from becoming out-of-bounds reads. Tests `LaunchKernelTests` run both methods through the production `LaunchServiceCalls` decoder on aarch64, x64 and rv64, including request fields, entry order and rights, success delivery, failure completion, fail-all and malformed-request refusals that never enter the kernel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2840, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
