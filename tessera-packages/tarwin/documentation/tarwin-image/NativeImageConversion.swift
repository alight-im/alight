import DocKit

/// Conceptual guide to the conversion contract of `tarwin-image-link`: how
/// a static position-independent link becomes the unsigned Tessera-profile
/// image of its role, and why every byte of that transformation is proof
/// rather than rewriting.
@DocPage(title: "Native image conversion", path: "tarwin/image/conversion")
enum NativeImageConversionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `tarwin-image-link` is the producer boundary where a conventional static position-independent ELF64 link — an `ET_DYN` carrying `.rela.dyn`, `.dynamic` and the ordinary dynamic-linking apparatus — becomes the unsigned Tessera-profile image of one role. The conversion is not a rewrite of the input's intentions. It is a proof that everything the input asked a dynamic loader to do can be restated exactly in the Tessera loader-record form, and a refusal of everything that cannot. An input whose relocations, bindings or metadata do not fit the profile never leaves the tool as an image, because a converter that guesses at the remainder would be minting artifacts its own consumers must later refuse.
        """#)

        DocText("Relocation consumption").docHeading(1).tocID("relocation-consumption")

        DocText(#"""
        `.rela.dyn` is the single source of the output `.tirload` relative table. Every dynamic relocation must be either the architecture's relative relocation — symbol zero, in writable file-backed data, aligned, unique, aimed inside the page-granularity memory extent of a load or exactly at the image-end boundary linker symbols name — or a consumed source binding fixup the format defines. Anything else refuses the link, because a foreign relocation type is a dynamic-loader contract the kernel loader never performs. The converter stores each relative addend in its slot and records the slot in the generated RELR-form table; the input relocation section itself does not survive.
        """#)

        DocText(#"""
        Target containment is measured against the memory extent, not the file extent. The unmapped ELF-header page below the first code page and the alignment gaps between protection classes are outside the image even when they lie below the image end, because no valid kernel memory exists there. The image-end boundary itself remains admissible because linker boundary symbols name it. This is the exact rule the kernel-side extent validator re-proves, so a relocation the converter admits is one the consumer admits for the same reason.
        """#)

        DocText(#"""
        A non-kernel input may carry DISPATCH64 data-field source fixups instead of an already formed dispatch-field table: the relocation type reserved for them, addend zero, no explicit type tag, the fixup offset naming a field that lies entirely in file-backed `.data.rel.ro`. The field's immutable word must be the exact featureless fallback entry of exactly one input dispatch set. The converter sorts those bindings into the output TLD1 v2 dispatch-field table without rewriting the field itself, treats the ELF symbol index as static-link bookkeeping rather than binding authority, and refuses malformed placements, ambiguous fallback words, nonzero addends or any combination with an input table that is already formed. The rule exists because a dispatch field is how a data word participates in indirect control flow; anything less exact would let static-link coincidences become runtime bindings.
        """#)

        DocText("Loader evidence carried exactly").docHeading(1).tocID("loader-evidence-carried-exactly")

        DocText(#"""
        An input `.tirload` is consumed as evidence, never copied. After the consumer's complete structural proof, its authenticated, import, runtime-entry, dispatch, TLS, GPU, feature and TLD1 v2 dispatch-field tables are re-emitted byte-exactly beside the generated RELR table, while any input relative table refuses the link — relative slots have exactly one source, the input `.rela.dyn`, and two competing claims of the same slot cannot both be true. The tables are validated as interconnected operands: dispatch fields name dispatch slots and initially hold the featureless fallback entry, TLS symbols lie in the one PT_TLS template, and the complete write set is disjoint, inside the reservation and inside authenticated writable file bytes.
        """#)

        DocText(#"""
        Allocated `.tirimport` and `.tirfeat` input sections remain allocated relocated-read-only image content at their exact virtual addresses; their import, runtime, dispatch and data slots stay zero and contiguous and their feature bytes byte-exact. A foreign relocation write into them, or one overlapping a dispatch field, never leaves the producer. This is the producer half of the consumer-proof boundary: because the loader will treat those bytes as the immutable half of a binding contract, their exact placement is part of what the signature covers.
        """#)

        DocText(#"""
        The non-loaded `.tirgpu`, `.ridlmeta`, `.tirdeps`, `.tirbridge` and `.tirrt` sections are carried byte-exactly in TVISA inventory order. Their formats remain the consumer-proof boundary; they are never loadable memory. Initializer metadata is the same shape of evidence: a non-loaded `.tirinit` is carried only after the complete v1 table validates — canonical priority and function-index order, zero reserved fields and image address, a nonzero type tag and an exact typed architecture entry for every record — because after signing the loader can only refuse a malformed table, never sort or repair it. The loaded trap-site table receives the same producer proof at the consumer boundary: `.tirtrap` remains read-only image content only when its exact count-prefixed entries are ordered, padded with zero and targeted at the architecture's exact trap instruction, so malformed registration evidence cannot become a successfully linked image. The unwind pair receives the registration consumer's proof before conversion succeeds: `.eh_frame_hdr` and `.eh_frame` must appear together as read-only image content, frame records must be well formed and linked to validated CIEs, call-frame instructions must decode completely inside their function's range, personality and language-specific data references must name read-only executable image content of the right kind, and the search header must decode exactly with defined encodings, ordered executable keys, FDE targets that are starts of real frame records and exactly one search-table reference to every validated frame record.
        """#)

        DocText("Exports and the kernel exception").docHeading(1).tocID("exports-and-the-kernel-exception")

        DocText(#"""
        For a non-kernel role the input `.dynsym` and `.dynstr` are the native export table rather than loader apparatus: every symbol must be a defined global function or data object of the image. The producer validates the pair and emits it as non-loaded metadata with section indexes retargeted to the output image. This is how a framework or driver publishes the symbols another image's imports bind against without any dynamic-loader machinery surviving into the artifact.
        """#)

        DocText(#"""
        The kernel itself carries neither exports nor the machinery of the other roles. `.eh_frame`, `.eh_frame_hdr` and `.tirlsda` are foreign sections in an image of role kernel — section 8.1 rule 4 builds the kernel without unwind tables or the language-specific data interpreted with them — and `tarwin-image-link` refuses them before layout rather than discarding them silently, because silent discard would hide a bad kernel link and carriage would put a forbidden mechanism in the image. The same sections are preserved in non-kernel roles as read-only authenticated content, because their runtimes do report unwinding through that inventory. TLS templates, allocated native-binding storage and unwind machinery are likewise kernel-foreign, and the verifier refuses them in kernel images even when the notes are internally consistent.
        """#)

        DocText("Layout and notes").docHeading(1).tocID("layout-and-notes")

        DocText(#"""
        The output memory image is four page-separated protection classes in ascending order — code read-execute, read-only data, relocated read-only data, writable data — with the TLS template a contiguous object of its own so `PT_TLS` can name exactly it. Nothing is ever writable and executable, and the first page of a kernel image is deliberately outside the load mappings so image-relative address zero names no valid kernel memory. The classes are page separated by construction, so no protection page is shared between classes and the consumer's protection map needs no rounding decision.
        """#)

        DocText(#"""
        The Tessera notes are produced in canonical form: the build identifier of note 1, the train and expiry of note 4, the CPU target and scalable-vector facts of note 5, the role of note 7. `--entitlements` gives the exact canonical entitlement array of note 3 — the empty array without it — and the linker refuses any spelling the consumer's canonical cursor cannot read to its end, so a grant no verifier can parse exactly never leaves the producer and the signature of note 2 covers bytes whose meaning is fixed. Entitlements are security evidence; a permissive parse at the producer would be a grant manufacturing facility.
        """#)

        DocText("Proof against both consumers").docHeading(1).tocID("proof-against-both-consumers")

        DocText(#"""
        Conversion is proven against the consumers rather than against its own intentions. The output is checked against tarboot's unsigned and signed ELF inspection and kernel installation boundary and against the kernel loader's unsigned-artifact and signing-candidate inspections, with the complete disjoint relocation write set and the writable file-backed load bytes the producer emitted. The position-agreement tests prove the linked kernel's measured geometry agrees with what the position lattice, placement draw and handoff validator will independently derive, so an image the producer accepts is placement evidence the boot chain can use without reinterpretation.
        """#)

        DocText(#"""
        The conversion is deterministic and reproducible: equal inputs produce byte-identical output regardless of the host, because the output derives only from input bytes, never from enumeration order, timestamps or host state. Reproducibility is what makes the build identifier of note 1 a stable artifact identity across independently built copies, and it is what lets the whole-archive boot-set identity bind composition, verification and signing to provably one object.
        """#)

        DocText("Half-million-slot scale").docHeading(1).tocID("half-million-slot-scale")

        DocText(#"""
        Conversion cost follows the input's own size. The benchmarks link images carrying half a million relocation slots and prove the conversion's work stays linear in what the input actually contains — the RELR emission, the write-set proof and the layout construction scan their operands once. Conversion sits on the critical path of every kernel and boot-image build, so its cost may not grow quadratically in relocation count or inventory size, and the benchmark evidence is part of the conversion contract rather than a performance afterthought.
        """#)
    }
}
