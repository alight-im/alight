import DocKit

/// Conceptual guide to the Tessera native-image format as produced and
/// validated by `tarwin-image`.
@DocPage(title: "Tarwin native image format", path: "tarwin/image/format")
enum NativeImageFormatGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Tarwin native image is still ELF64, but only a deliberately narrow Tessera profile of ELF64. It is little-endian, position-independent, linked for exactly one of aarch64, x64 or rv64, has no interpreter or dynamic-loader dependency and carries its loading contract in Tessera notes plus the native loader-record section. The format is a security boundary: bytes that merely resemble ELF are not evidence until the loader's inspection accepts every structural rule.
        """#)

        DocText("Memory image").docHeading(1).tocID("memory-image")

        DocText(#"""
        Loadable memory is divided into protection classes. Code is read-execute, read-only data is read-only, relocated data becomes read-only after relocation, and writable data never becomes executable. Classes are page separated in the producer image so no protection page is shared with another class. The first page of a kernel image is not part of a load mapping, which keeps image-relative address zero from naming valid kernel memory.
        """#)

        DocText(#"""
        The kernel role is narrower than the other native-image roles. It has no unwind tables or language-specific unwinding data, no TLS template and no dynamic relocation mechanism beyond relative relocations tarboot or the soft-reboot path applies before entry. Executables, frameworks and drivers may carry the complete TVISA unwind inventory — `.eh_frame_hdr`, `.eh_frame` and `.tirlsda` — plus the TLS, import, export, dispatch, initializer, GPU, runtime and bridge metadata their own loader contracts define, but every byte still has to be validated as signed image evidence rather than passed through as an opaque section.
        """#)

        DocText(#"""
        The one-gibibyte image-extent ceiling is likewise kernel evidence, not a generic native-image restriction. It exists because every one of the kernel's 2^18 virtual positions must be able to hold the complete measured extent. `NativeImageExtents` therefore models the role-independent ascending protection-class shape without that ceiling; the producer enforces `kernelImageByteLimit` only when metadata names the kernel role and verifies non-kernel artifacts at the same unbounded-by-lattice ceiling that `verifyImageArtifact` uses. Zero-fill memory can make that extent large without making the signed file large, so producer validation still bounds every file extent and relocation write exactly.
        """#)

        DocText(#"""
        `PT_TLS` is a singular contiguous template when present, not a second load mapping. Its file prefix must be authenticated file bytes at the same image displacement as its memory extent. `PT_GNU_RELRO` ranges are canonical in the Tessera profile: ascending and disjoint in program-header order, with adjacency permitted. The loader refuses ambiguous geometry rather than repairing it.
        """#)

        DocText("Tessera notes").docHeading(1).tocID("tessera-notes")

        DocText(#"""
        The Tessera notes are the image's self-describing evidence. Note 1 carries the BLAKE3-256 build identifier. Note 2 carries the hybrid signature envelope. Note 3 carries the canonical entitlement array. Note 4 carries build train, TIR version and expiry train. Note 5 carries the TVISA target, feature list and scalable-vector evidence. Note 6, present only in a finalized image, carries the TVISA-input hash followed by the finalizer build hash. Note 7 carries the image profile and kind. The producer emits these in canonical form; the verifier does not infer missing facts or repair noncanonical encodings.
        """#)

        DocText(#"""
        The build identifier is a recomputation boundary, not a string in a report. Verification removes the signature-dependent bytes in the exact way the wire format defines, recomputes the identifier over the immutable image and compares it with note 1. A signed image is then verified over the exact transcript the format fixes. The two signatures are Ed25519 and ML-DSA-65; both must verify against the leaf keys of the carried chain before the artifact is even self-contained signature evidence. Enrollment, revocation and validity time are additional installation evidence, not properties artifact bytes can grant themselves.
        """#)

        DocText("Finalization").docHeading(1).tocID("finalization")

        DocText(#"""
        Finalization is an explicit artifact transformation before signing. `finalizeNativeImage` accepts only verified unsigned bytes of the requested role, appends note 6 to the authenticated note stream, recomputes note 1 over the enlarged artifact and returns an unsigned finalized image. Repeating finalization is refused because note 6 is singular; applying it after signing is refused because the hybrid proof must cover finalization evidence rather than being silently invalidated.
        """#)

        DocText(#"""
        The transformation deliberately does not shift `.tirload`, pass-through metadata, string tables or the section table. It copies the one verified note stream into newly aligned unallocated file space, retargets both `PT_NOTE` and `.note.tessera` to that exact stream and leaves superseded bytes unreferenced. This preserves every loader-visible metadata offset while making the ELF section representation and program-header note stream identical, as the format requires.
        """#)

        DocText(#"""
        Verification discovers finalization from the artifact, never from a mode flag. An unfinalized candidate must not carry note 6 and a finalized candidate must carry exactly one well-formed note 6. The verifier reports both 32-byte finalizer hashes. When a caller supplies independent finalization evidence, note 6 must match both hashes exactly; evidence supplied for an unfinalized artifact is a validation failure, not an ignored option.
        """#)

        DocText("Loader records").docHeading(1).tocID("loader-records")

        DocText(#"""
        `.tirload` is the native loader directory. In the producer pipeline it is not copied blindly from the input link. Relative relocation slots are derived from the input `.rela.dyn` and emitted as the RELR-form relative table; authenticated input loader metadata is structurally consumed and re-emitted beside it. This prevents a foreign dynamic loader contract from surviving conversion under a native-image label.
        """#)

        DocText(#"""
        The only dynamic relocations admissible for conversion are the architecture's relative relocation with symbol zero and the consumed source-binding fixups the format explicitly defines. Relative slots must be aligned, unique, inside writable file-backed data and aimed inside the mapped image extent or at the exact image-end boundary used by linker boundary symbols. Slots in the unmapped header page or alignment gaps are refused. The output stores each addend in its slot and records the slot in the relative table; it does not retain the original relocation section.
        """#)

        DocText(#"""
        Import, runtime-entry, dispatch, TLS, GPU, feature and dispatch-field tables are validated as interconnected operands. Dispatch fields name dispatch slots and initially hold the exact featureless fallback entry. TLS symbols must lie in the one PT_TLS template, and their destination slots must remain RELRO at the same image displacement after relocation sealing. A producer or verifier that accepts one table without the others has not validated the image: signed artifact verification composes the linkage consumer's production proof that the complete write set is disjoint, inside the reservation and inside authenticated writable file bytes before any run-time write. Unsigned interchange input is not a loader `InspectedImage`, so the verifier reports that deeper executable boundary as not applicable rather than weakening the type separation that keeps unsigned interchange bytes out of the signed process-image type flow.
        """#)

        DocText("Initializer metadata").docHeading(1).tocID("initializer-metadata")

        DocText(#"""
        `.tirinit` is signed metadata, never memory mapped as part of a protection class. Its records are canonical and priority ordered, with typed native entry points. Conversion validates the complete table against the output image's executable bytes, and independent verification repeats the proof over the artifact's general ELF file/RVA correspondence, because after signing the consumer can only refuse a malformed table, not sort or repair it. This is one example of the format's rule that signed metadata is exact producer evidence.
        """#)

        DocText("Native export table").docHeading(1).tocID("native-export-table")

        DocText(#"""
        `.dynsym` and `.dynstr` are not the dynamic loader's resolution apparatus in a Tessera image. Together they are TVISA's optional native export contract: a zero first symbol followed only by global default-visibility function or object definitions. A function export must name a typed landing pad of the image architecture in executable storage. An object export must name process-wide storage of the correct class; thread-local storage has no single process address and cannot be exported. Names are exact byte strings and one name may have only one export. Conversion retargets every section index to the output image, while independent verification reproduces the complete target and uniqueness proof over signed bytes. The kernel role carries no such interface at all.
        """#)

        DocText("Trap-site table").docHeading(1).tocID("trap-site-table")

        DocText(#"""
        `.tirtrap` is different evidence: it is loaded read-only image memory interpreted by trap registration, not non-loaded metadata. Its count-prefixed entries must be tightly packed, strictly ordered and zero padded, and every target must be the architecture's exact trap instruction in file-backed executable bytes. Both conversion and independent verification apply that complete proof; the linker must not emit a table the loader would refuse, and verification must not report a malformed table as opaque authenticated content.
        """#)

        DocText("Unwind-table structure").docHeading(1).tocID("unwind-table-structure")

        DocText(#"""
        `.eh_frame_hdr` and `.eh_frame` are one optional pair, never independent section-name decorations. A present pair occupies read-only loaded bytes; the frame section is a complete sequence of length-prefixed records whose CIEs are version 1 and whose FDEs link backward to validated CIEs, and the header decodes exactly as a sorted binary-search table using defined GNU exception-header encodings. Conversion and independent verification enforce that structural contract before the image can be produced or reported. They also apply the registration consumer's semantic depth: CFI streams must decode and advance inside the containing function range, personality targets must be executable, resolvable LSDA references must form valid landing/action/type/filter tables, executable search keys must name executable memory, every resolvable FDE target must be the start of a real frame record and those rows must index every validated frame record exactly once.
        """#)

        DocText("Section-table discipline").docHeading(1).tocID("section-table-discipline")

        DocText(#"""
        ELF section headers are optional in the wire representation but not a side channel. When a section table is present, nonzero sections use only the exact native-image, Tessera-note or native dynamic-table names assigned to the format and do not duplicate those names. A `.note.tessera` section must be the non-loaded ELF representation of exactly the PT_NOTE bytes the loader parses; it cannot claim allocated memory or a different note stream.
        """#)

        DocText(#"""
        This rule matters because otherwise unsigned or malformed metadata could ride inside an image that passes the loaded-segment checks. The producer strips dynamic-linking apparatus rather than hiding it in sections, while keeping the native dynamic export containers TVISA assigns. Foreign allocated sections fail conversion before layout.
        """#)

        DocText("Roles").docHeading(1).tocID("roles")

        DocText(#"""
        Note 7 separates the complete valid matrix: application executables, frameworks and plug-ins; system executables, frameworks and plug-ins; driver-profile drivers; and the kernel. Verification cross-checks the required role against those bytes after structure and signature proof, because a valid image of the wrong role is not evidence for the artifact being validated. Frameworks and plug-ins have no process entry point; application and system executables must enter through the startup ABI's fixed-tag `_tarwin_process_start` landing pad; drivers and the kernel use their own role-specific entry contracts. Kernel images additionally have a bounded zero-based extent, while non-kernel images follow their own loader contracts. Role validation is narrower than note comparison for the kernel: even when note 7 honestly says kernel and note 1 has been recomputed, verification refuses PT_TLS, `.tdata`, `.tbss`, unwind-table sections, a native export pair and allocated `.tirimport`/`.tirfeat` native-binding storage because IM-002, IM-057 and sections 7.5 and 8.1 do not admit that machinery in kernel images.
        """#)

        DocText(#"""
        Role is therefore part of validation input, not something inferred from a filename. Boot-set verification knows the required role of every fixed member and every policy-named driver. Single-image verification takes the role explicitly, accepting every valid format role rather than only the boot-set subset, and defaults to kernel only because the tool's primary use is kernel-image validation.
        """#)
    }
}
