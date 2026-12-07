import DocKit

/// DocKit conversion of `PR-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-058 — Verified probe admission is one composition operation: split the resident…", path: "tarwin/decisions/pr/pr-058-verified-probe-admission-is-one-composition-operation-4f29db9c")
enum DecisionPR058VerifiedProbeAdmissionIsOneComposition4F29DB9C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Verified probe admission is one composition operation: split the resident image/signature wire, authenticate the exact image half with the fixed workspace verifier, and only then parse the canonical ELF and manifest from that same immutable half. Verification computes the BLAKE3-256 build identifier before either cryptographic primitive so signer-key revocation, exact-image revocation and the returned identity all describe the bytes being authenticated. The verified backing implementation is a fixed-slot W^X/pin owner, not a page-table policy: text and helper-vector protection spans are page-rounded for overlap exclusion but exact byte spans are passed back to the port; reservations are taken before primitives can block, vector-before-text rollback is atomic from the caller's view, unseal requires the exact live span, and every map pin receives a nonzero slot token whose exact token is required for unpin.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires signed canonical probes and sandboxed execution but does not say how the kernel composes verification with parsing or how a composition protects pinned code and helper-vector memory without allocation. Keeping authentication first prevents unauthenticated bytes from becoming structure, while parsing the same copy preserves PR-048's no-time-of-check/time-of-use invariant. Fixed slots keep attach and detach allocation-free in the kernel; exact unseal/token matching turns a double-free or overlapping protection request into a counted refusal instead of a protection downgrade of the wrong range.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2994, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
