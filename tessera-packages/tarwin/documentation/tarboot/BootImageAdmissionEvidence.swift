import DocKit

/// Conceptual guide to the exact structural evidence produced before native
/// image authentication and installation.
@DocPage(title: "tarboot native-image admission evidence", path: "tarwin/tarboot/image-admission-evidence")
enum TarbootBootImageAdmissionEvidenceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Native-image admission has two boundaries that must not be collapsed. Structural ELF inspection decides whether immutable bytes are the kind of native Tessera image the loader is even allowed to consider. Authentication then decides whether those exact bytes, notes and loaded pages are trusted. A signature cannot repair malformed image structure, and well-formed structure never authorizes execution.
        """#)

        DocText("Inspection before trust").docHeading(1).tocID("inspection-before-trust")

        DocText(#"""
        tarboot inspects the ELF container in place. It proves the fixed ELF64 header, target machine, program-header table, load ordering, file-page separation, note layout, section inventory, RELRO geometry, TLS shape and optional loader-record section before any executable mapping exists. The bytes remain an immutable snapshot; every offset in the result refers to that snapshot rather than to a future virtual address.
        """#)

        DocText(#"""
        `inspectELF` remains the small compatibility API: nil means refusal and a nonnil `InspectedImage` means structural preflight passed. Composition code that needs deterministic diagnostics should use `inspectELFAdmission` with an `ELFInspectionRefusal` out parameter, or `inspectELFRefusal` in tests and tools. The typed evidence is produced by the same inspection pass rather than by a second parser that could drift from admission behavior.
        """#)

        DocText("What exact means").docHeading(1).tocID("exact-evidence")

        DocText(#"""
        Exact evidence names the first structural rule that failed in inspection order. A malformed note record is `.malformedTesseraNote`; a note program header claiming a virtual image address is `.invalidNoteProgramHeader`; a complete Tessera image with no signature note is `.missingSignature`. These are different operational facts even though all three correctly end in refusal.
        """#)

        DocText(#"""
        Required-note evidence uses semantic cases rather than wire numbers. `.missingRequiredNote(.entitlements)`, `.train`, `.target` and `.profile` identify which policy input is absent, while `.missingRequiredNote(.buildID)` identifies absent image identity. Finalization has separate positive and negative cases because a finalizer is mandatory for one artifact shape and forbidden in the other.
        """#)

        DocText(#"""
        The evidence is not an operator sentence and not a recovery instruction. It is stable input to boot diagnostics. User-facing text can be localized or revised without changing admission semantics, while tests can compare enum values directly instead of depending on prose.
        """#)

        DocText("Failure precedence").docHeading(1).tocID("failure-precedence")

        DocText(#"""
        Inspection order follows the immutable artifact itself: snapshot and ELF identity first, then program headers in file order, then aggregate requirements such as entry coverage and required notes, then sections, RELRO, loader records and Tessera-specific segment contracts. Precedence exists only to make several simultaneous defects deterministic. Every case is a complete refusal; there is no warning severity and no partial admission.
        """#)

        DocText(#"""
        Signature absence is evaluated after structural inspection because a signed-image API must first know that it is looking at a coherent Tessera image. `.missingSignature` therefore means the rest of the structural contract passed. It does not mean the image may execute unsigned; the unsigned diagnostic inspector has a separate self-contained build-ID rule and never grants launch authority.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing")

        DocText(#"""
        Tests should damage one artifact fact and expect the one typed refusal for that fact, then independently prove that the erasing optional API and exact-evidence API agree across systematic byte damage. Scale tests should place large but valid inventories in front of the parser, such as hundreds of unrelated note records, and prove admission remains correct without copying or recursion. Tests must not assert formatting strings, note wire numbers or performance constants as product behavior.
        """#)
    }
}
