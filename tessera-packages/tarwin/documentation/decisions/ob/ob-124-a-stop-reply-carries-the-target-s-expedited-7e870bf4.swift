import DocKit

/// DocKit conversion of `OB-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-124 — A stop reply carries the target's expedited frame-pointer, stack-pointer and…", path: "tarwin/decisions/ob/ob-124-a-stop-reply-carries-the-target-s-expedited-7e870bf4")
enum DecisionOB124AStopReplyCarriesTheTarget7E870BF4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A stop reply carries the target's expedited frame-pointer, stack-pointer and program-counter registers before its thread field whenever the composition supplies the exact captured register set for the stopped thread in the architecture's own register-byte layout. `DebugTargetArchitecture` fixes the canonical sets — x29/sp/pc on aarch64, rbp/rsp/rip on x64 and fp/sp/pc on rv64 — encoded as protocol `number:value;` fields in the same target byte order as `g` and `p`. Their presence makes the reply a `T` packet even on a one-processor target. A register whose span the composition cannot describe is omitted rather than invented, and a thread-stop-info answer for another thread carries no register fields because the existing accessors name only the selected thread. The serial, network-endpoint and network-device synchronous-stop boundaries have forms that pass the stopped thread's exact register accessors through unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Before this decision every stop notification required at least one whole-register-set round trip before LLDB could place the interrupted boot instruction or begin a backtrace. On the polled serial transport that is the difference between immediate evidence and several seconds of register traffic at every breakpoint, step and interrupt. The fields are optional in the protocol but exact here because they come from the same captured bytes the debugger could read afterwards; omitting them is preferable to guessing when the composition cannot prove which CPU's captured set an accessor names. Keeping the canonical sets beside the target descriptions prevents each transport from choosing a different diagnostic subset.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3135, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
