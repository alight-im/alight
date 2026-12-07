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
        Train evidence has one calendar implementation. tarboot's `LoaderTrainVersion` is the security package's `TarwinTrainVersion`, not a parallel struct with the same fields, so native-image train admission and cumulative revocation lists consume the same validated value type. The note-admission state machine remains loader-local because profiles and expiry windows are image policy; the YY.M.W calendar, Thursday-week validity rule and successor arithmetic used by expiry windows are shared security evidence.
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

        Initializer evidence is validated at the same pre-measurement boundary when `.tirinit` is present. tarboot never runs those initializers and never stores an execution plan; it proves the version-one `TINI` header, exact record count, zero reserved fields, canonical strictly ascending priority/function order and every tagged architecture-specific local function entry in the immutable image. An absent section is an empty initializer list. A malformed table refuses the boot-set member with typed `BootImageInitializerRefusal` evidence before its embedded signer proof is even consulted, because a later early-process start failure would otherwise be hidden inside an already measured archive. Kernel-profile staging is stricter because there is no process initializer phase at kernel entry: even a well-formed nonempty table is exact `forbiddenInitializers` evidence rather than dead content silently carried into the measured handoff.
        """#)

        DocText("Propagation through boot composition").docHeading(1).tocID("composition-propagation")

        DocText(#"""
        Exact evidence does not stop at the ELF parser. Boot-set native-image admission returns `BootSetNativeImageRefusal`, which identifies the deterministic inventory role and separates archive-member substitution, structural ELF failure, wrong profile or kind bytes, malformed train evidence, wrong-train and expired-delivery refusal, malformed or unsupported CPU-feature evidence, scalable-vector incompatibility, malformed initializer-table evidence, executable/library entry-shape mismatch and refusal of the member's own embedded proof or signer class. Train admission precedes CPU evidence, matching the loader's section 7.2 order. Embedded-proof authentication returns the enrolled signer class rather than a boolean, and the composition applies section 25.3 before measurement: the release key signs any early profile, the user platform key only system-profile images of the standard installation its archive signature establishes, a developer key only in measured developer mode, and a device key never passes this unfinalized early-boot boundary. `prepareMeasuredKernelBoot` carries the refusal enum through `.nativeImageRefused` rather than reducing it to a role or boolean.
        """#)

        DocText(#"""
        Measured-kernel preparation has two further exact boundaries. `measuredKernelGeometryAdmission` reports why the measured kernel cannot produce one contiguous private reservation, including structural evidence and unrepresentable extent arithmetic. `installMeasuredKernelAdmission` then orders train, architecture baseline, CPU-feature, scalable-vector and platform image-policy admission before nested `KernelImageInstallationRefusal` evidence for profile, placement, loader-record and relocation staging. The broad boot outcomes carry these payloads through both UEFI and raw-SoC composition.
        """#)

        DocText(#"""
        The nil-returning geometry, raw-SoC placement and installation functions remain compatibility wrappers only. They must call the checked implementation, so old callers and exact callers cannot drift into different admission behavior. `SoCMeasuredKernelPlacementRefusal` likewise separates measured-geometry evidence, missing fresh entropy, impossible virtual geometry and physical-placement exhaustion. Composition must not use a broad refusal to retry with a different image, address or archive; exact evidence is diagnostic state for a terminal refusal of the authenticated bytes being considered.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing")

        DocText(#"""
        Tests should damage one artifact fact and expect the one typed refusal for that fact, then independently prove that the erasing optional API and exact-evidence API agree across systematic byte damage. Initializer tests additionally hold validation equal to the kernel loader's initializer inspector across systematic table damage, while composition tests prove a malformed table is refused before measurement. Scale tests should place large but valid inventories in front of the parser, such as hundreds of unrelated note records or thousands of canonical initializer records, and prove admission remains correct without copying or recursion. Tests must not assert formatting strings, note wire numbers or performance constants as product behavior.
        """#)
    }
}
