import DocKit

/// DocKit conversion of `PR-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-023 — Hybrid probe-signature verification proves byte-range disjointness before writing the…", path: "tarwin/decisions/pr/pr-023-hybrid-probe-signature-verification-proves-byte-range-2d0e0405")
enum DecisionPR023HybridProbeSignatureVerificationProvesByte2D0E0405 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hybrid probe-signature verification proves byte-range disjointness before writing the canonical message or invoking a primitive: caller-pinned scratch may not overlap the detached signature, either trusted public key or the ML-DSA work buffer, and the work buffer may not overlap those immutable inputs. Range arithmetic overflow or a missing nonzero buffer base is invalid input, and cryptographic work is never invoked after such failure. The image remains composition-pinned disjoint behind its byte accessor because a closure cannot expose the image object's physical range.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires the device signature to authenticate exact immutable image bytes. Unsafe verification workspaces can otherwise alias trusted signature or key bytes, so canonical-message construction or primitive workspace writes would mutate evidence while it is being verified. Type-level `UnsafeRawBufferPointer` immutability does not rule out aliasing through a separate mutable buffer; exact integer range checks make the workspace contract enforced rather than advisory, while the byte-accessor boundary keeps the only uninspectable image-memory obligation explicit at the composition boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 354, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
