import DocKit

/// DocKit conversion of `BO-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-020 — Authenticate a full boot set in one scan of the immutable archive: required-role…", path: "tarwin/decisions/bo/bo-020-authenticate-a-full-boot-set-in-one-scan-c0a76b18")
enum DecisionBO020AuthenticateAFullBootSetInC0A76B18 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Authenticate a full boot set in one scan of the immutable archive: required-role spellings and policy-named boot drivers are uncompressed, nonempty members; `system.trfs.root` is exactly one nonzero 32-byte hash; and member digests are checked in deterministic order (kernel, `boot.json`, init, DeviceKit manager, LibTessera, system root, drivers in load order, then device-tree overlays in application order) before any payload is interpreted. Members tarboot authenticates for consumption do not use the archive container's zstd option.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.3 fixes the inventory but not how compression, member authentication ordering or repeated archive scans compose in the no-allocation loader. Uncompressed members are the bytes tarboot consumes and the bytes BLAKE3 digests authorize, avoiding a second decompression attack surface in the boot profile; one scan and a fixed digest order keep malformed-input cost linear and make partial-cryptography states impossible to reinterpret.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 282, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
