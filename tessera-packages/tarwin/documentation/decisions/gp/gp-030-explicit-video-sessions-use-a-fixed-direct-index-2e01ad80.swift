import DocKit

/// DocKit conversion of `GP-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-030 — Explicit video sessions use a fixed direct-index generation-ticket registry distinct…", path: "tarwin/decisions/gp/gp-030-explicit-video-sessions-use-a-fixed-direct-index-2e01ad80")
enum DecisionGP030ExplicitVideoSessionsUseAFixed2E01AD80 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Explicit video sessions use a fixed direct-index generation-ticket registry distinct from contexts and resources. A trusted family capability proof names the exact decode/encode kind, codec, profile, level, resolution range, reference capacity, output format, isolation and protected-path evidence; creation fails unless it admits the immutable session descriptor exactly. Session proof resolution recomposes the live context and current executable/job entitlement intersection, including protected class for protected sessions. Kernel object validation composes process/context/device/epoch and enforces protected-memory direction and matching video operation admission, but deliberately does not assign bitstream, reference, reconstruction, entropy or output roles; family command validation owns those roles and all bitstream or firmware parsing. Removal requires positive drain evidence before generation retirement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 22 requires explicit codec/profile/level/resolution/reference/output/protected facts, failure when hardware codec, isolation or protected path support is absent, and explicit video objects, but does not define the kernel representation or a portable object-role taxonomy. The registry uses the same fixed generation-ticket discipline as contexts/resources so admission and validation are constant-time and stale numerical IDs are not authority. Kind belongs inside the trusted capability proof because decode and encode hardware evidence are not interchangeable even when client entitlements include both. Restricting the portable kernel to identity, lifetime, entitlement and protection composition avoids inventing codec semantics or allowing payload parsing to become a kernel correctness dependency.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1303, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
