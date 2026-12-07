import DocKit

/// DocKit conversion of `VM-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-032 — tvmm direct-boot installation consumes only already authenticated and extracted inputs.", path: "tarwin/decisions/vm/vm-032-tvmm-direct-boot-installation-consumes-only-already-83364602")
enum DecisionVM032TvmmDirectBootInstallationConsumesOnly83364602 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm direct-boot installation consumes only already authenticated and extracted inputs. Its kernel bytes are already relocated initialized image content at the reservation base rather than an ELF file; trailing BSS and padding are machine-zeroed; machine-owned placement supplies the architecture-page-aligned physical base in TBIB, while the separately supplied physical entry may be an offset into that reservation. The DT-based installer requires a complete exact-size flattened device tree and refuses a template carrying RSDP rather than silently dropping firmware authority. Kernel, device-tree, boot-set and handoff extents are page-aligned extents inside contiguous guest RAM, validated as one disjoint memory-map composition before the first write, zeroed completely, and written once; a memory-write failure refuses entry because cold memory may already be partial. Initial vCPU programming is a separate backend boundary: tvmm pairs the entry with the architecture-exact §6.6 handoff argument state, while the backend owns mode, MMU/identity-map, cache, interrupt and secondary-CPU facts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.2 requires direct Tarwin boot but does not define where authenticated boot-set bytes become guest memory or which actor owns physical placement and entry state. Keeping extraction and cryptography out of the installer prevents a second unauthenticated interpretation path; treating placement as machine composition prevents image metadata from claiming physical authority. Complete zeroing is required because the reservation includes BSS and padding visible to the guest, while prevalidating disjointness is the only way zeroing cannot destroy neighboring RAM. Separating register arguments from architectural entry mode mirrors section 6.6 without pretending tvmm's portable layer can implement machine-state instructions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1723, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
