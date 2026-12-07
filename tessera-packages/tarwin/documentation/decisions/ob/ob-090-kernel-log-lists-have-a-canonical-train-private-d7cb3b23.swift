import DocKit

/// DocKit conversion of `OB-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-090 — Kernel log lists have a canonical train-private binary wire form (TKLL, version 1): a…", path: "tarwin/decisions/ob/ob-090-kernel-log-lists-have-a-canonical-train-private-d7cb3b23")
enum DecisionOB090KernelLogListsHaveACanonicalD7CB3B23 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel log lists have a canonical train-private binary wire form (`TKLL`, version 1): a fixed 32-byte header carrying the exact `tessera.kernel` subsystem and entry count, then four-byte category/level/action entries. Parsing rejects the whole list for any wrong length, reserved byte, subsystem, version or invalid entry; encoding is byte-for-byte canonical and false output means no list may be published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.1 says log lists set what is recorded per category, and Ember §6.4 defines ordered exact subsystem/category/level entries. The in-memory hot matrix alone gave no exact service-to-kernel input representation; closures are not a transport. A fixed binary wire keeps installation allocation-free and auditable while preserving first-match behavior and default-disable semantics. The subsystem is explicit because the log-list contract names triples even though this control input is only valid for the kernel subsystem.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2895, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
