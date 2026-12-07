import DocKit

/// DocKit conversion of `AX-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-031 — Lazy x64 AMX state uses a separate pinned standard-format XSAVE area rather than…", path: "tarwin/decisions/ax/ax-031-lazy-x64-amx-state-uses-a-separate-pinned-b79ac026")
enum DecisionAX031LazyX64AmxStateUsesAB79AC026 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lazy x64 AMX state uses a separate pinned standard-format XSAVE area rather than enlarging the fixed eager machine context. XTILECFG is exactly the architectural 64-byte component and XTILEDATA exactly the architectural 8,192-byte component; their offsets are CPUID leaf-D machine evidence, must be 64-byte aligned, at or after the end of the fixed legacy/XSAVE-header prefix, nonoverlapping and wholly inside caller-pinned 64-byte-aligned storage. Save and restore use a mask-exact privileged primitive carrying both XCR0 component bits 17 and 18 through EDX:EAX; scheduler ownership and interrupt exclusion decide when the primitive runs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 makes ordinary vector state eager and AMX lazy, while section 5 requires exact architectural state. AMX's tile data alone is larger than the fixed 1 KiB ordinary XSAVE image, so placing it in every machine context would tax every thread for an optional unit. A separate hardware-offset area preserves the standard XSAVE format and allows the scheduler's lazy ownership rule, while validating the complete component extents prevents a malformed feature snapshot from silently clipping state. The primitive performs no XFD or ownership policy because mixing those distinct controls would obscure which composition failed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1543, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
