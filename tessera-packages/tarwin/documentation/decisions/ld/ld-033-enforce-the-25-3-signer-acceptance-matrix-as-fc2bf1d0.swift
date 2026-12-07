import DocKit

/// DocKit conversion of `LD-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-033 — Enforce the §25.3 signer acceptance matrix as independent execution-admission evidence…", path: "tarwin/decisions/ld/ld-033-enforce-the-25-3-signer-acceptance-matrix-as-fc2bf1d0")
enum DecisionLD033EnforceThe253SignerAcceptanceFC2BF1D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Enforce the §25.3 signer acceptance matrix as independent execution-admission evidence: Tessera release signatures are always admitted; device signatures require validated finalization evidence and proof that the key belongs to this device; developer certificates require developer mode; user-enrolled platform keys require a standard installation and a system-profile native image. Boot-set, probe and JIT-code admission use the same matrix at their own artifact boundaries rather than pretending those artifacts are native ELF images.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.3 separates signer classes and acceptance conditions, while note 7 exposes only the native image profile/kind and note 6 exposes finalization. The signer class, installation kind, device-key provenance and developer mode cannot be derived from image bytes, so they must be caller-established evidence. Treating note-7 system profile as the loader-visible boundary of a user-built system image is the narrowest native-image reading; boot sets, probes and JIT memory have different artifact formats and remain outside this ELF admission wrapper.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1010, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
