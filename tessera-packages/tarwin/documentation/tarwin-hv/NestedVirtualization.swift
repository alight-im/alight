import DocKit

/// Conceptual subsystem page for Tarwin's nested virtualization control
/// contract and hardware/software composition.
@DocPage(title: "Tarwin nested virtualization architecture", path: "tarwin/hv/nested")
enum TarwinNestedVirtualization {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Nested virtualization is optional hypervisor functionality, not a baseline guest feature. It exists only when every host processor has coherent hardware evidence for the same nested-control architecture. When that evidence is absent, `configuration.nested` is unavailable rather than partially emulated. When it is present, the guest sees a controlled virtualization architecture whose authority remains with Tarwin's outer hypervisor.
        """#)

        DocText("The register page is a control contract").docHeading(1).tocID("control-contract")

        DocText(#"""
        The guest-visible control state is a four-KiB register page on machines whose virtual bits fit that page and a sixteen-KiB page where wider control state requires it. Slots zero through fifty-three are architecturally assigned and their reserved bits are validated exactly. A malformed control image never selects a partial inner CPU. Writes are atomic across all slots: the coordinator preflights every slot, publishes the complete accepted image, and rolls back publication if any piece is invalid. This removes the dangerous intermediate state in which a vCPU appears half-entered or half-configured.
        """#)

        DocText(#"""
        Outer interception always wins. If the outer hypervisor must observe an operation, the inner control bitmap cannot make that operation direct in the guest. The inverse is not true: an inner intercept may add exits. This precedence rule preserves Tarwin's resource and security authority while still letting a guest hypervisor implement its own policy over the subset it is legitimately delegated.
        """#)

        DocText("Reflection and entry completion").docHeading(1).tocID("reflection")

        DocText(#"""
        A reflected exit is a completed architectural event delivered to the inner hypervisor, not a fresh outer trap. Its qualification encoding is exact and architecture-independent at the boundary. A reflected exit skips the completed `enterGuest` transition: the inner CPU is already inside the nested execution context, so completing entry again would duplicate budget, interrupt and register publication. Hardware outer CPUs expose `completeNestedEntry` separately for exactly this reason.
        """#)

        DocText(#"""
        Run budgets reserve one quantum for the entry-completion edge before guest execution consumes the remainder. The coordinator composes outer counter scaling with inner execution, publishes the architectural exit writeback and only then exposes the consumed budget. This order matters to cancellation: request-exit remains an independent state transition and a canceled run is never mistaken for a valid nested completion.
        """#)

        DocText("Stage-one translation is evidence-bearing").docHeading(1).tocID("stage-one")

        DocText(#"""
        Nested translation uses separate stage-one walkers for aarch64, x64 and rv64 rather than a pretend universal page-table format. Each walker models the architecture's hierarchical entries, access and dirty behavior, permission filtering and leaf-size rules. Extension bits are admitted only with machine evidence: aarch64's 52-bit output descriptor format requires FEAT_LPA2 evidence and guarded-page leaf metadata requires FEAT_BTI evidence, rv64 shadow-stack memory requires Zicfiss evidence, Svnapot requires its extension evidence, PBMT encodings require Svpbmt and software-reserved bits 60/59 require their exact evidence, and x64 user-page protection keys require CR4.PKE evidence. A leaf that is invalid under the exposed extension closure is not translated as a close-enough ordinary leaf.
        """#)

        DocText(#"""
        This evidence-bearing design is what makes nested translation testable without host execution. Portable behavioral tests can use real radix-table bytes and exact architectural encodings, while hardware coordinators can later supply real processor entry and interception. Passing bytes through without modeling those rules would make the TVISA interpreter fast-looking but architecturally meaningless.
        """#)

        DocText(#"""
        On aarch64 the stage-one regime is architecturally two banks rather than one table plus an address-size limit. Slots nine and ten are the low TTBR0-style bank. When control bit thirteen is admitted, slots fifty-two and fifty-three carry an independently configured high TTBR1-style bank: its own virtual width, physical width, granule, feature evidence and root. Translation first determines canonical ownership. Bits above the low width must be zero for TTBR0, while the same bits must all be one for TTBR1; the hole between those forms faults before either table is read. Once a half owns an address, the same evidence-bearing radix walker performs table access, hierarchical permission filtering and access-state updates. The high bit has no x64 or rv64 meaning and is malformed in direct translation; when it is clear, both high-half slots are reserved zero so an accidental later write cannot activate stale state.
        """#)

        DocText(#"""
        FEAT_LPA2 is intentionally evidence-bearing rather than a width hint. When admitted, descriptor bits 9:8 become output-address bits 51:50 for the four- and sixteen-KiB granules, while descriptor bit 51 remains the dirty-bit-management bit. The nested walker validates output bits against the admitted width before permissions or access-state updates, rejects the sixteen-KiB descriptor address holes exactly as in the base format and decodes table and leaf descriptors with the same high-output rule. Leaf shape is part of that format too: the sixteen-KiB granule's level-one sixty-four-GiB block exists only with LPA2 evidence and is reserved in the base format. Root table addresses receive the same width validation in all three architecture walkers before any table word is used. For aarch64, without LPA2 evidence a physical width above forty-eight bits is malformed control, so a guest hypervisor cannot smuggle a second descriptor format into shared radix-table bytes.
        """#)

        DocText(#"""
        Slot fifty-one carries the x64 protection-key register PKRU when the inner machine exposes CR4.PKE. The slot is zero-reserved on aarch64 and rv64 and exactly thirty-two bits on x64. It is control state rather than a TVISA general register because an inner guest changes protection domains architecturally through a system-register exit handled by its hypervisor, which then publishes the next control image. The x64 walker interprets leaf bits 62...59 only under CR4.PKE evidence: the access-disable bit blocks both read and write data access, the write-disable bit blocks writes alone, neither bit restricts instruction fetch, and supervisor data access to a user page remains subject to the key when SMAP otherwise permits it. Disabled-key bits remain inert metadata rather than becoming invented permissions or reserved-word failures.
        """#)

        DocText("Hardware and interpreter composition").docHeading(1).tocID("composition")

        DocText(#"""
        Tarwin separates three layers that are easy to conflate. The architecture port proves what hardware exists and intersects it machine-wide. The nested-control engine validates the guest hypervisor's control page, intercepts, translation configuration and reflected exits. The hardware outer CPU protocol enters real nested execution when the machine supports it and otherwise leaves the TVISA interpreter as the architectural software engine. Neither layer is allowed to invent evidence owned by another.
        """#)

        DocText(#"""
        The audit distinction remains important: a correct control engine, walker or portable coordinator is not yet proof that a booted hypervisor has run that engine on FEAT_NV2, VMCS shadowing, nested SVM or rv64 nested-H hardware. Those are separate acceptance rows. The subsystem design nevertheless keeps the boundary narrow: when a hardware port arrives, it supplies evidence, entry and interception primitives, not a second semantic model.
        """#)

        DocText("Nested confidential attestation").docHeading(1).tocID("attestation")

        DocText(#"""
        Confidential execution and nested execution are independent machine capabilities. Their composition is therefore not implied by either bit alone: a port exposes nested confidential attestation only when the hardware combination can protect the inner principal and still produce platform-authenticated evidence for it. On ordinary TVISA hardware evidence the `attest` instruction is undefined before any guest memory is read. On an admitted confidential combination, refusal for an unprotected principal is an unprotected-access exception rather than silent success or an empty report.
        """#)

        DocText(#"""
        The report itself is a fixed 104-byte architectural object: format tag, measurement, guest challenge and platform authentication suffix. Tarwin never synthesizes the measurement or signature. The hardware port returns the authenticated object and the engine performs the memory transfer. Challenge collection and report publication resolve every touched page before use, and the complete report destination is validated before the platform is asked for evidence. Publication copies the original bytes first and rolls back already-written pieces if backing memory fails part-way through, so a nested guest cannot observe half of one report and half of another. This is an integrity boundary, not merely a convenience copy.
        """#)

        DocText("Interrupt state under nesting").docHeading(1).tocID("interrupts")

        DocText(#"""
        Interrupt files are architectural state and therefore participate in nested execution rather than being hidden behind a doorbell optimization. On rv64 the IMSIC file's pending/enabled bitmaps, indirect-register pairing, threshold, delivery control and TOPEI claim semantics are modeled exactly. An inner hypervisor that reprograms or inspects the file sees architectural behavior; an outer direct-injection optimization may use the same state only when it preserves those semantics. Doorbell writes remain message posts, not register writes.
        """#)
    }
}
