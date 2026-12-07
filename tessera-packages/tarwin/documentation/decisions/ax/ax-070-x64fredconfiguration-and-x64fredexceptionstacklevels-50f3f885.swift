import DocKit

/// DocKit conversion of `AX-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-070 — X64FREDConfiguration and X64FREDExceptionStackLevels encode the two FRED control MSRs…", path: "tarwin/decisions/ax/ax-070-x64fredconfiguration-and-x64fredexceptionstacklevels-50f3f885")
enum DecisionAX070X64fredconfigurationAndX64fredexceptionstacklevels50F3F885 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `X64FREDConfiguration` and `X64FREDExceptionStackLevels` encode the two FRED control MSRs before any entry-path switch-over. The configuration constructor accepts only a nonzero 4 KiB-aligned canonical kernel-half user entry point whose architectural kernel entry 256 bytes later is canonical too; bits [8:6] are the redzone count in 64-byte frames, bits [10:9] the default interrupt stack level, and bits [5:0] plus bit 11 are rejected when set. The raw decoder applies the same architectural validation rather than treating every nonzero MSR image as a valid Tarwin one. The stack-level image is exactly two bits for each of exception vectors 0...31; vectors outside that range take the configuration default because they have no field in the MSR.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 makes FRED a used-when-present x64 feature but does not fix how Tarwin represents its control MSRs. The entry-point alignment and +256 user/kernel split are architectural facts, while canonical-kernel validation prevents a malformed composition or corrupted MSR image from being accepted as an entry authority. Keeping vector-level editing as a pure exact replacement lets the later entry integration choose Tarwin's per-exception stack policy without duplicating encoding logic. Tests cover field placement, round-trip decode, reserved-bit and range refusal, low-half and Sv48/Sv57 canonical boundaries, exact per-vector replacement and clearing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2865, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
