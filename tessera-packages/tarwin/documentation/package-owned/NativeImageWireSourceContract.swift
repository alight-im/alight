import DocKit

/// Package-owned wire-format contract converted from `tessera-packages/tarwin/tarwin-loader/IMAGE-WIRE.md`.
///
/// The conversion preserves the source prose, tables, links, decision records and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Tarwin native image v1 — producer, signer and loader contract", path: "tarwin/loader/native-image-wire-source-contract")
enum NativeImageWireSourceContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The linker emits an unsigned intermediate; a separate signer writes note 2. The envelope and transcript below define v1, not which identities a particular train trusts. Existing TVISA A.2 tables retain their encodings. No producer may emit a dummy signature, drop an unsupported relocation, or mark an unsigned artifact executable.
        """#)

        DocText("Common encodings").docHeading(1).tocID("common-encodings")

        DocMarkdown(#"""
        Integers below are packed unsigned little-endian; there is no implicit alignment or trailing data. An RVA is a u64 virtual offset relative to the ET_DYN load bias (ELF p_vaddr space), never a file offset. A text field is u16 byte length then that many nonempty UTF-8 bytes with no NUL. A feature set is u16 count then that many feature-name texts, strictly ascending by raw UTF-8 bytes and unique, using the target's TVISA names. A version is three u8 values year/month/week per TIR §24.1. Reject unknown versions, invalid ranges and nonzero reserved bits. Check all arithmetic before converting file extents or allocating.
        """#)

        DocText("PT_NOTE descriptors (owner eight bytes `Tessera\\0`)").docHeading(1).tocID("pt-note-descriptors-owner-eight-bytes-tessera-0")

        DocMarkdown(#"""
        Use standard ELF note framing: 12-byte namesz/descsz/type, owner, descriptor, four-byte alignment; zero padding excluded from descsz. Exactly one each of 1–5 and 7; one 6 for a finalized image only. An unsigned **intermediate** may omit note 2; it is never eligible for launch.

        For unsigned interchange omit note 2. Carry 3/4/5/7 as explicit image metadata; missing input fails linking. The PT_NOTE may reference non-loaded file bytes with p_vaddr=0. Place note 1 after the end of the last page-rounded PT_LOAD file range even before signing.

        Each PT_LOAD starts on a target page boundary in the file and in memory; nonempty file ranges occur in segment order and never share a file page. ELF p_align congruence alone is insufficient. A zero-file-size BSS-only segment consumes no file pages.

        When PT_GNU_RELRO appears, every nonempty range is in ascending, disjoint image-address order in program-header order. Adjacent ranges are permitted; overlap and descending order are malformed, not input for the loader to sort. A zero-length range carries no coverage and does not participate in that ordering. Each range's memory extent must lie in PT_LOAD memory at the same image displacement, and its file-backed prefix must use the same displacement in the segments' file bytes.

        | Type | Descriptor bytes |
        | --- | --- |
        | 1 | 32 raw BLAKE3 bytes. No prefix. |
        | 2 | ASCII `TSG1`, u32 chainBytes, chainBytes bytes of RFC 8785 JSON for the two cert chains (the `chain` object, not the package signature, of TIR §29.4), raw 64-byte Ed25519 signature then raw 3309-byte ML-DSA-65 signature. No embedded private keys. |
        | 3 | RFC 8785 UTF-8 JSON array of distinct granted entitlement names sorted by raw bytes; `[]` grants none. A signed image's grants must not exceed what its policy authorizes. |
        | 4 | Build train, TIR version, expiry train, in that order: 9 bytes. |
        | 5 | Target name text, feature set, u8 svec mode (0 agnostic, 1 fixed), u8 vscale (0 if agnostic; otherwise the target's valid nonzero vscale per TVISA §15.2). |
        | 6 | TVISA hash then finalizer build identifier: 32 raw bytes each. Take target, features and svec from 5, not a duplicate. |
        | 7 | u8 profile (app/system/driver/kernel = 0/1/2/3), u8 image kind (executable/framework/plug-in/driver/kernel = 0/1/2/3/4); combinations per TVISA §6.6. |

        Note 5 contains the **complete** sorted set of TVISA feature names implied by
        the target, including inherited target features and modifier additions (TVISA
        §§30.1–30.2), not just features in excess of the baseline. A tuning suffix
        never changes the set. For example, `aarch64.base` has 17 names and `x64.v3`
        has 25 (including the x86-64-v2 names and CET/crypto extensions). An empty,
        partial or augmented set is not equivalent to the declared baseline. The
        guest must additionally check the actual hardware against the **entire**
        architecture baseline, including requirements with no TVISA feature name.
        """#)

        DocText("Digest and signing boundary").docHeading(2).tocID("digest-and-signing-boundary")

        DocMarkdown(#"""
        The authorized signer finalizes the ELF layout, including the actual chain and final descriptor sizes, before hashing. For ID calculation, hash the whole file in file order, substituting 32 zeros for note 1's descriptor and omitting **only** the two raw signature byte ranges in note 2. Thus the chain, header offsets, lengths, padding and every other byte are covered. No GNU/TIR secondary ID is patched on the Tarwin path. The hash before the signer adds the envelope is not the signed artifact's ID.

        Place notes 1 and 2 after the end of **all** PT_LOAD file ranges rounded up to the target page size, in non-loaded file pages. Then canonical offsets and bytes of all executable pages are identical to the file's; proof tree length is final file length minus 3373 bytes. No change to an executable page can hide in an omitted or substituted range. BSS/padding needs separate segment handling; do not map adjacent file contents as executable padding.

        The hybrid transcript is ASCII `Tarwin native image v1`, one NUL, raw build ID, then for each note in order **4, 5, 3**: u32 descriptor byte length and exact descriptor bytes. Sign those bytes (not a package/delivery digest). Both proofs must verify with the authorized identity; local trust anchors, revocation, purpose, expiry and installation policy still apply. Release signing belongs to the pipeline, development signing to the developer identity, finalization to the device signing service. A different hardware envelope needs an agreed version, not a single-signature fallback.

        Use pure Ed25519 (RFC 8032) and pure ML-DSA-65 (FIPS 204) with the empty context, not prehashed variants. Their raw signatures are adjacent, in that order. Reject extra bytes. The TSG1 chain length counts only the exact canonical JSON bytes.

        **W0 emulator development identity.** Generate a fresh QEMU-only CA and two code-signing leaves, with the same leaf subject and one common self-signed root. Never ship private key material, trust a root supplied by the image, or put this CA in the release or developer trust stores. For a disposable QEMU standard-installation guest, the harness explicitly enrolls this identity as its platform key. That authorization is scoped to a debug W0 kernel (kernel/kernel, no user entitlements), the intended train and CPU, and the validity of both leaves. Certified installations, release builds, general developer certificates and unenrolled machines must reject it. Revoking or replacing the enrolled identity invalidates its old images. Do not translate a hosted signature check into an unconditional in-guest success.
        """#)

        DocText(".tirload directory").docHeading(1).tocID("tirload-directory")

        DocMarkdown(#"""
        Unique ELF SHT_PROGBITS section found by section name; flags zero or SHF_ALLOC (read-only). Not in writable/executable segments, PT_NOTE, section names or ELF headers. Ordinary ELF64 section numbering; no new PT_NOTE or vendor program header. File extent alone is not permission to apply a record.

        Header: ASCII `TLD1`, u16 version=1, u16 tableCount=8, u32 totalBytes, u32 reserved=0. Next eight entries, each `u32 start, u32 byteLength, u32 recordCount, u32 reserved=0`. Starts are section-relative, first start=144; payloads are tightly consecutive in the specified order; last end=totalBytes=sh_size. Empty tables have zero count and zero length (except the GPU scalar). All table counts must consume their ranges exactly; reject overlaps, gaps, arithmetic overflow or trailing bytes.

        | Table, in order | One record |
        | --- | --- |
        | Relative | u64 ELF RELR word; count is encoded word count, not decoded slot count. Even words are RVAs, odd words are bitmaps of the next 63 slots. |
        | Authenticated relative | u64 slot RVA, u32 nonzero TVISA type tag. The original slot word is the target RVA, not a signed pointer. |
        | Imports | u64 slot RVA, u8 symbol kind (0 function / 1 data), u8 module kind (0 RIDL / 1 package framework), 16 raw ABI UUID bytes in TVISA byte order, u32 type tag (nonzero function / zero data), module text, symbol text. No platform weak imports. Enforce TVISA UUID rules and RIDL link checks. |
        | Runtime entries | u64 slot RVA, u16 runtime identifier per TVISA §26 RUNTIME. Resolve only known entries and validate the target's runtime ABI/tag. |
        | Dispatch | u64 slot RVA, u32 nonzero type tag, u16 nonzero candidate count; per candidate u64 entry RVA and feature set, in preference order. Each target must be a valid local function entry of that type, not an arbitrary executable address. |
        | TLS offsets | u64 slot RVA, u64 symbol offset within this image's PT_TLS block. Installed value is the process's signed TP-relative offset per TVISA §19.2. |
        | GPU count | Exactly one u32, including zero; must match .tirgpu's entry count (absence means zero). |
        | Feature bytes | u64 byte RVA and feature-name text, in .tirfeat byte order. Exactly one record per byte; function of CPU features, not an unchecked value. |

        Validate every destination, cross-table overlap, target, section count and binding against the **same immutable image** before any write. RELR/auth/TLS update authorized relocatable data only, never code; import/runtime/dispatch/feature slots obey TVISA A.2 location, type, size and order and become RELRO. The kernel profile allows relative relocations only. No ET_DYN load, boot or signature can pass on the strength of structural validation alone.

        Carry UUIDs, module kinds and function tags from the source metadata through the linker; do not infer them from names. Main-executable local-exec TLS constants resolve at link time per TVISA §19.2 and need no record. Shared/framework TLS requiring load-time resolution uses a RELRO slot, never a text patch. An empty feature table is valid only when no feature bytes remain to be filled.

        For v1, `.tirimport` follows TVISA A.2: four u32 counts (function imports, data imports, runtime entries, dispatch sets), then initially zero contiguous u64 slots for function imports, runtime entries, dispatch sets, and finally data imports. Its file extent and RVA must correspond in both a writable non-executable PT_LOAD and PT_GNU_RELRO. Each descriptor class is in ascending slot order; function import records precede data import records. No other record may patch the header or slots. Dispatch candidates are 16-byte-aligned file-backed local RX entries with the set's tag and the ISA landing pad per TVISA §17.2. These checks do not prove a callee's semantic type or resolve a remote import.
        """#)

        DocText("TLD1 version 2: DISPATCH64 data fields").docHeading(2).tocID("tld1-version-2-dispatch64-data-fields")

        DocMarkdown(#"""
        In both versions, every Dispatch record must contain a featureless default member (TVISA §16.2), even if no data field references it.

        Use version 2 **only** when a nonempty ninth table, **Dispatch fields**, follows Feature bytes. The magic and the first eight table encodings are unchanged; tableCount is 9 and the first payload starts at 160. Without dispatch fields emit the original v1/8 layout byte-for-byte. Reject unknown or mixed version/count pairs and empty v2 field tables. This versions the directory, not the native-image signing transcript.

        Each record is two little-endian u64s: field RVA, dispatch slot RVA. Field RVAs are strictly increasing. The entire aligned 8-byte destination is in `.data.rel.ro`, file-backed by a writable, non-executable PT_LOAD and PT_GNU_RELRO at the same file offset, outside TLS and the entire `.tirimport` section. Fields may share a dispatch slot but must not overlap one another or any other relocation write, including decoded RELR slots and individual feature bytes. The source relocation has zero addend and no explicit tag. Reject unsupported writable/TLS placements; do not relocate such objects into RELRO or drop their fixups.

        The referenced slot must be a Dispatch record in this image. The file word at the field is the RVA of that record's **first** candidate with an empty feature set; reject a missing fallback or mismatched word. It is neither a selected address nor authority to use the fallback. Validate the entire immutable image and all typed candidate entries first. For each set, select the first eligible candidate in preference order using trusted CPU features, once. Write the same selected virtual address into its slot and all referring fields. On AArch64 sign each separately with the process IA key, the set's tag and that destination's final address (TVISA §17.4); never copy a signed slot word. On x64/RV64 write the plain selected address. Seal private RELRO before execution. Kernel images and the restricted W1 intake continue to refuse dispatch.
        """#)

        DocText("`.tirinit` initializer table").docHeading(1).tocID("tirinit-initializer-table")

        DocMarkdown(#"""
        The optional non-loaded SHT_PROGBITS `.tirinit` section carries the native initializer list that Tarwin §7.2 item 5 makes the kernel loader run. It has zero ELF flags and a zero image address, never overlaps a PT_LOAD or PT_NOTE extent, and is absent when the image has no initializers. Being non-loaded does not remove it from authentication: it is ordinary signed image bytes, so note 1 and the hybrid signature cover it exactly like the rest of the file.

        Version 1 encoding, all integers little-endian:

        | Offset | Content |
        | --- | --- |
        | 0 | ASCII `TINI` |
        | 4 | u16 version, exactly 1 |
        | 6 | u16 zero |
        | 8 | u32 nonzero record count |
        | 12 | u32 zero |
        | 16 | tightly packed records, exactly count × 20 bytes and no trailing bytes |

        One record is `u64` entry image RVA, `u32` nonzero TVISA type tag, `u16` priority, `u16` zero, `u32` original TVISA global function index below 2^28. Records appear in canonical strictly ascending `(priority, function index)` order. The loader rejects unordered input rather than sorting it, and rejects every entry that is not a valid aligned local function entry with the architecture landing pad and matching tag. Initializers of a process image run on the process main thread at process start; initializers of an image loaded later run on the loading thread. In both cases the loader emits none until loader-record writes, RELRO sealing and trap/unwind registration have completed.

        The handoff to the executable entry has one loader gate after that work: every process-main-thread initializer has been emitted, LibTessera's singular in-image system-call interval is registered, the executable entry is the fixed-tag `_tarwin_process_start` local landing pad of the authenticated image, and the entry page is present, readable and executable in the final protection plan. That plan is kernel-owned evidence independent of the image bytes and exactly one byte per page of the executable's reservation; a prefix, superset, aliasing buffer or another image's plan is no evidence at all. Only then does the loader produce the exact entry PC, bootstrap-channel argument and system-call interval for the thread machine; it never enters user mode itself.
        """#)

        DocText("Producer/consumer check").docHeading(1).tocID("producer-consumer-check")

        DocMarkdown(#"""
        From the loader package run `swift run inspect-unsigned aarch64 path/to/output.elf` (also `x64`, `rv64`; add `--finalized` if note 6 is present and `--no-entry` for a library). This checks an actual producer artifact without a signing key: notes, TLD1 record structure, and BLAKE3 over the whole file with the ID field zeroed. It never executes the file and is not an alternate launch path.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
