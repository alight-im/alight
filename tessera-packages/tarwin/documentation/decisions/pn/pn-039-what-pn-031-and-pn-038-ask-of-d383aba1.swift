import DocKit

/// DocKit conversion of `PN-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-039 — What PN-031 and PN-038 ask of a composition is code, not a convention: the nested…", path: "tarwin/decisions/pn/pn-039-what-pn-031-and-pn-038-ask-of-d383aba1")
enum DecisionPN039WhatPn031AndPn038D383ABA1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        What PN-031 and PN-038 ask of a composition is code, not a convention: the nested package `record/` (module `TarwinPanicRecord`) holds the code-to-diagnostic mapping, the cause's log record, the snapshot of the stopped machine over the capture area, `KernelLog` and `KernelTraceRings` (with PN-038's oldest-slot rule), `reportPanicCause` for `PanicPlatform.publish` and `writePanicRecord` for `PanicPlatform.writeRecord`. It depends on `TarwinPanic`, `kcore` and `tarwin-trace`; `TarwinPanic` and `TarwinPanicEntry` still depend only on `kcore`. The live probe and the hosted test kernel both call it and keep no glue of their own; the hosted kernel now has a kernel log and trace rings for it to read. Its functions carry no `tarwin.context` annotation and it is not run through `tarwin-kernel-check`: the functions of `tarwin-trace` it calls declare no context, so the claim could not be checked. `record/check-embedded.sh` holds it to no-allocation Embedded Swift on the three targets, marked `unsafe`, no unwind tables and no floating-point registers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The same eighty lines stood in the probe and, in a weaker form (no rings), in the hosted kernel, and the linked kernel would have needed a third copy; a rule that exists only as copies drifts. A package of its own for the reason of PN-036: the base package's builds must not resolve the trace package. An any-context annotation that the checker cannot follow into its callees would be an unverified statement in the one path where it matters.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2803, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
