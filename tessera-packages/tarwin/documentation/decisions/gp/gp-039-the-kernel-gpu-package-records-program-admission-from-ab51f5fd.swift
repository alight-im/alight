import DocKit

/// DocKit conversion of `GP-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-039 — The kernel GPU package records program admission from a verified-module record…", path: "tarwin/decisions/gp/gp-039-the-kernel-gpu-package-records-program-admission-from-ab51f5fd")
enum DecisionGP039TheKernelGpuPackageRecordsProgramAB51F5FD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel GPU package records program admission from a verified-module record (verifier identity, digest, family, revision, one engine bit) and does not itself verify device binaries; a program belongs to exactly one of the render or compute classes and one engine class.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 2, 23 and 25 forbid unverified code in drivers and give compilation to trusted backends; Tarwin.md section 25 gives verification to the loader. The spec does not say where the result meets the driver, so the registry is that meeting point and nothing else.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2351, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
