import DocKit

/// DocKit conversion of `EX-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-011 — Job.create/setPolicy decode the 64-byte JobPolicy wire as little-endian u32/u32/u64…", path: "tarwin/decisions/ex/ex-011-job-create-setpolicy-decode-the-64-byte-jobpolicy-1994a672")
enum DecisionEX011JobCreateSetpolicyDecodeThe641994A672 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Job.create`/`setPolicy` decode the 64-byte JobPolicy wire as little-endian u32/u32/u64 pairs; `maxThreads` reads as per-process because the tree enforces it per process. `memoryLimit`/`cpuShare` zero inherit the effective ceiling; axes absent from the wire (entitlements, jetsam, I/O rank, kill-on-close) always inherit, and denials are unioned with the ceiling since tightening may only add them. Unknown flag bits and out-of-range values are InvalidArgument; `Job.kill` requires Manage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 11.2 names only two inherit-on-zero fields and does not say how the public struct maps to the kernel policy. Inheriting the inexpressible axes is the only reading in which a child can never exceed its parent; the union keeps the tree tightening equality meaningful for denials.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 693, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
