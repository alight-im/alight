import DocKit

/// DocKit conversion of `DV-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-025 — A DriverContext.firmware(name) request names the exact declared resource path byte for…", path: "tarwin/decisions/dv/dv-025-a-drivercontext-firmware-name-request-names-the-exact-0cf884a9")
enum DecisionDV025ADrivercontextFirmwareNameRequestNames0CF884A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A `DriverContext.firmware(name)` request names the exact declared resource path byte for byte; paths are opaque lookup keys, never joined or normalized. The handout compares the SHA-256 of exactly the sealed bytes against the pipeline's signed per-resource digest evidence (outside the manifest shape validator, per DV-021); both a name the package does not declare and a declared resource whose bytes are absent are DK-0030 missing firmware, and any digest mismatch is the DK-0030 mismatch case. The granted Memory object is sealed, read-only and never executable, carries the verified digest and byte count, and an empty image is refused even when its digest matches.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §17.3 requires the manager to verify the hash "against the package" before handing over a sealed read-only image but does not define how a name resolves, which digest evidence is authoritative, or what happens to malformed requests. Exact-key lookup avoids inventing path semantics inside the package boundary; measuring exactly the sealed bytes rather than a separately read copy is the only comparison that proves what the driver received, and a writable or executable grant would void §17.1's never-executed rule and the verified digest itself.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1133, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
