import DocKit

/// Evidence-class navigation index for the Tarwin coverage ledger.
///
/// Every quotation in this page is verbatim text from
/// `tessera-packages/tarwin/docs/coverage.md`, grouped by the open gate the
/// ledger sentence itself names. This page adds no evidence and no
/// interpretation: the requirement ledger, the sequence supplements and the
/// closing evidence sections remain the canonical records, and where this
/// index and those pages could ever differ the canonical pages govern.
@DocPage(title: "Tarwin coverage evidence classes", path: "tarwin/coverage/evidence-classes")
enum CoverageEvidenceClasses {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Purpose and extraction rule").docHeading(1).tocID("purpose-and-extraction-rule")

        DocMarkdown(#"""
        Tarwin evidence is classified by what it does not prove. The coverage ledger states that classification sentence by sentence: bullets in the sequence supplements close with an explicit statement of the evidence class and the acceptance gate the evidence does not reach. This page indexes those terminal classification sentences verbatim so a reader can survey the evidence classes without folding one class into another. The index is mechanical: a sentence is indexed when it is the final sentence of a supplement bullet, joins an evidence-class word to an explicit negative and begins with a classification subject, meaning a pronoun subject such as "This", "These", "It", "They", "Both", "All of this" or "None of this", or a subject of the form "The … evidence" or "The supplemental …". Sentences declaring what a supplement does not list are scope boilerplate rather than evidence classification and are not indexed. Sentences are grouped by the first open gate they name, so a sentence naming several gates appears once, under its first gate. Each sentence is followed by its source supplement range in parentheses; those parentheses are navigation metadata, not source text. If the same sentence closes bullets in several supplements it appears once for each source range, so the count audits supplement instances rather than deduplicating reused boilerplate. Classification statements inside paragraphs, the requirement table and the closing evidence sections are not indexed here and remain canonical in their own pages.
        """#)

        DocMarkdown(#"""
        The root rule of the ledger, from its release-status paragraph, is: "Those hosted boots are development evidence only: they are not native hardware or QEMU acceptance." Nothing in any supplement weakens that rule.
        """#)

        DocMarkdown("Index completeness").docHeading(1).tocID("index-completeness")

        DocMarkdown(#"""
        At this conversion the index carries 99 verbatim classification-sentence instances from the thirty-five sequence supplements. When a new supplement lands, its terminal classification sentences are indexed here in the same request; when a supplement is corrected, the affected sentence is corrected here in the same request. The count is an audit fact, not a cap.
        """#)

        DocMarkdown("Not native or reference-ISA acceptance").docHeading(1).tocID("not-native-or-reference-isa-acceptance")

        DocMarkdown(#"""
        These sentences name the gate the ledger repeats most often: the evidence in front of them is development evidence and is not native hardware or reference-ISA acceptance.
        """#)

        DocMarkdown(#"""
        All of this remains `tarwin-hosted` development evidence, never native or reference-ISA acceptance. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        This is host-tested transport behavior, not a hardware family queue or native GPU acceptance result. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        These are energy accounting and host power-policy integration facts, not physical power endurance or native frequency hardware evidence. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        Both remain `tarwin-hosted` development evidence, not native acceptance or a complete verified guest application launch path. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        This is broader `tarwin-hosted` development evidence, still not native or reference-ISA acceptance. (sequences 19035–19052).
        """#).docListItem()

        DocMarkdown(#"""
        This is host-backend behavior, not a Tarwin-native network acceptance gate. (sequences 18863–18946).
        """#).docListItem()

        DocMarkdown(#"""
        None of this is native acceptance evidence. (sequences 18863–18946).
        """#).docListItem()

        DocMarkdown(#"""
        This is macOS user-mode scheduler-hint evidence, not native scheduler acceptance. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        This remains macOS development evidence, not guest application I/O or native storage acceptance. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        These are package-composition facts, not native-boot evidence. (sequences 18789–18819).
        """#).docListItem()

        DocMarkdown(#"""
        This is a package-composition fact, not native memory-management acceptance. (sequences 18789–18819).
        """#).docListItem()

        DocMarkdown(#"""
        This is macOS user-mode development evidence, not native scheduler acceptance. (sequences 18789–18819).
        """#).docListItem()

        DocMarkdown(#"""
        These are hosted user-mode facts, not native boot evidence. (sequences 18716–18788).
        """#).docListItem()

        DocMarkdown(#"""
        This is macOS media-exclusion development evidence, not native storage acceptance. (sequences 18649–18715).
        """#).docListItem()

        DocMarkdown(#"""
        These are host composition and hosted-machine facts, not native secondary CPU or MMU acceptance. (sequences 18573–18648).
        """#).docListItem()

        DocMarkdown(#"""
        These are host composition and real restoration-path tests, not native MMU or device acceptance. (sequences 18540–18572).
        """#).docListItem()

        DocMarkdown(#"""
        This remains host, ring-host, xHCI-model and QEMU development evidence, not a native DeviceKit launch or physical USB test. (sequences 18510–18539).
        """#).docListItem()

        DocMarkdown(#"""
        These rows execute production probe machinery on hosted virtual CPUs; the compiler's source verifier and signed native-image loading remain separate evidence and the rows are not acceptance-catalog completion. (sequences 18510–18539).
        """#).docListItem()

        DocMarkdown(#"""
        This corrects hosted user-mode timing evidence; it is not native timer hardware acceptance. (sequences 18510–18539).
        """#).docListItem()

        DocMarkdown("Not physical-hardware acceptance").docHeading(1).tocID("not-physical-hardware-acceptance")

        DocMarkdown(#"""
        These sentences separate emulator, simulation, host-probe and package evidence from acceptance on physical hardware.
        """#)

        DocMarkdown(#"""
        It is QEMU page-table-walker evidence, not physical FEAT_HAFDBS acceptance. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        These are model/host-backend ownership proofs, not hardware nested-virtualization acceptance. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        These are simulation/package proofs, not physical USB-device or remote MPTCP-peer interoperability results. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        These remain QEMU/host probes, not physical CPU or watchdog acceptance. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        The walker evidence covers exact permission, reserved-encoding and accessed/dirty behavior in the nested translation model, not a hardware rv64 shadow-stack execution. (sequences 19035–19052).
        """#).docListItem()

        DocMarkdown(#"""
        The evidence is behavioral report decoding against the HID descriptor in host tests; it is not physical keyboard or operating-system input-stack evidence. (sequences 19035–19052).
        """#).docListItem()

        DocMarkdown(#"""
        This is device-model host-test evidence, not a new Linux-guest or physical-network acceptance result. (sequences 19035–19052).
        """#).docListItem()

        DocMarkdown(#"""
        These are host, embedded-compile and QEMU probe facts, not physical-hardware acceptance. (sequences 19022–19034).
        """#).docListItem()

        DocMarkdown(#"""
        This is hosted power-policy integration evidence, not physical battery or thermal endurance evidence. (sequences 19022–19034).
        """#).docListItem()

        DocMarkdown(#"""
        These are host-composition facts with no physical-vCPU claim. (sequences 18996–19021).
        """#).docListItem()

        DocMarkdown(#"""
        This closes the old-rate interval at the machine transition rather than at request publication, but no physical frequency or energy endurance result is implied. (sequences 18947–18995).
        """#).docListItem()

        DocMarkdown(#"""
        These are host and QEMU probe facts, not firmware or physical-hardware acceptance. (sequences 18947–18995).
        """#).docListItem()

        DocMarkdown(#"""
        These are host/package evidence, not firmware or hardware boot acceptance. (sequences 18863–18946).
        """#).docListItem()

        DocMarkdown(#"""
        These are simulation, package and QEMU evidence, not physical-device acceptance. (sequences 18863–18946).
        """#).docListItem()

        DocMarkdown(#"""
        This is architecture-package and QEMU probe evidence, not physical-power or hardware acceptance. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        The evidence covers scans, allocation and compaction appearing with input history; it remains hosted driver evidence rather than physical-input acceptance. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        This is device-simulation evidence, not physical USB-audio acceptance. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        These are QEMU machine-boundary facts, not physical-processor acceptance. (sequences 18789–18819).
        """#).docListItem()

        DocMarkdown(#"""
        These are QEMU machine-boundary facts, not physical-processor acceptance. (sequences 18716–18788).
        """#).docListItem()

        DocMarkdown(#"""
        These are QEMU machine-boundary facts, not physical-processor acceptance. (sequences 18649–18715).
        """#).docListItem()

        DocMarkdown(#"""
        These are host and firmware-description facts, not physical-device acceptance. (sequences 18716–18788).
        """#).docListItem()

        DocMarkdown(#"""
        This strengthens host media validation; it is not physical removable media or power-loss evidence. (sequences 18510–18539).
        """#).docListItem()

        DocMarkdown(#"""
        These remain emulator and host gates, not physical acceptance. (sequences 18365–18471).
        """#).docListItem()

        DocMarkdown(#"""
        These are still emulator/boot-chain development gates, not physical acceptance. (sequences 18293–18364).
        """#).docListItem()

        DocMarkdown(#"""
        This is emulator firmware evidence, not physical performance acceptance. (sequences 18293–18364).
        """#).docListItem()

        DocMarkdown(#"""
        These are still emulator/host gates, not physical acceptance. (sequences 18265–18292).
        """#).docListItem()

        DocMarkdown(#"""
        These remain composition and hosted/emulator evidence, not confidential-machine or hardware GPU acceptance. (sequences 18265–18292).
        """#).docListItem()

        DocMarkdown(#"""
        These remain emulator and hosted-machine development gates, not physical acceptance. (sequences 18102–18264).
        """#).docListItem()

        DocMarkdown(#"""
        These are host/emulator composition facts, not hardware GPU or confidential-machine acceptance. (sequences 18102–18264).
        """#).docListItem()

        DocMarkdown("Not booted-kernel, firmware-boot or target acceptance").docHeading(1).tocID("not-booted-kernel-firmware-boot-or-target-acceptance")

        DocMarkdown(#"""
        These sentences separate composition, tooling and host evidence from booted-kernel, firmware-boot, signed-userland and other target boot acceptance.
        """#)

        DocMarkdown(#"""
        These are host composition and package proofs, not a new firmware boot or signed userland launch. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        This is release/compose tooling evidence, not target boot acceptance. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        These are host memory-composition proofs, not booted-kernel pressure evidence. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        This closes a wrong-process/wrong-level accounting race in lifecycle host tests; it is not target memory-pressure acceptance. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        This closes direct-entry substitution evidence in host composition tests; it is not a new firmware boot result. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        These are host-validated loader and security facts; they do not yet constitute a complete signed userland launch on a booted kernel. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        These are concurrency-unit and compile/profile proofs, not linked-kernel or scheduler acceptance evidence. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        These are artifact-validation facts, not proof that a release booted. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        This is a host-validated fail-closed artifact rule for boot-set assembly and consumption; it does not add a new boot result. (sequences 19035–19052).
        """#).docListItem()

        DocMarkdown(#"""
        These are hosted macOS process-supervision facts, not proof of the complete guest application launch path. (sequences 19035–19052).
        """#).docListItem()

        DocMarkdown(#"""
        This strengthens evidence hygiene without itself adding a boot, conformance or performance verdict. (sequences 19035–19052).
        """#).docListItem()

        DocMarkdown(#"""
        This strengthens CI evidence hygiene but does not itself add a boot, conformance or performance verdict. (sequences 19022–19034).
        """#).docListItem()

        DocMarkdown(#"""
        This is host-side admission evidence, not a booted user process. (sequences 18996–19021).
        """#).docListItem()

        DocMarkdown(#"""
        This is planner and artifact-reproduction evidence, not boot acceptance. (sequences 18863–18946).
        """#).docListItem()

        DocMarkdown(#"""
        These are host and package-composition facts, not target filesystem acceptance. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        This is host artifact-verification evidence, not a firmware boot. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        This closes the wrong-process death-attribution and accounting class that generation wrap would reintroduce, and is host package evidence rather than a booted lifecycle conformance capture. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        These are boot-composition facts, not linked-kernel boot evidence. (sequences 18789–18819).
        """#).docListItem()

        DocMarkdown(#"""
        These are host-side and hosted-composition facts, not target-captured §35 diagnostic evidence beyond what the table records. (sequences 18789–18819).
        """#).docListItem()

        DocMarkdown(#"""
        These are package-level facts with host tests, not guest-boot evidence on a hypervisor machine. (sequences 18789–18819).
        """#).docListItem()

        DocMarkdown(#"""
        These are composition facts, not linked-kernel boot evidence. (sequences 18716–18788).
        """#).docListItem()

        DocMarkdown(#"""
        These are composition and freestanding-compile facts, not linked-kernel boot evidence. (sequences 18649–18715).
        """#).docListItem()

        DocMarkdown("Not interoperability results").docHeading(1).tocID("not-interoperability-results")

        DocMarkdown(#"""
        These sentences separate package and host evidence from interoperability with real peers and machines.
        """#)

        DocMarkdown(#"""
        The evidence is package behavior plus allocation-free compilation, not production kernel composition or a remote-peer interoperability result. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        This improves fail-closed diagnostic behavior but is still host/protocol evidence rather than a live cross-machine debug acceptance gate. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown("Not release or suite acceptance").docHeading(1).tocID("not-release-or-suite-acceptance")

        DocMarkdown(#"""
        These sentences separate composition and development gates from release and suite acceptance.
        """#)

        DocMarkdown(#"""
        The supplemental `hosted.syscall.*` row remains outside acceptance traceability, and every row is hosted development evidence rather than three-ISA acceptance. (sequences 18863–18946).
        """#).docListItem()

        DocMarkdown(#"""
        This is a package benchmark, not the section 34 performance gate. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        These strengthen or preserve the evidence already recorded without moving any release boundary. (sequences 18820–18862).
        """#).docListItem()

        DocMarkdown(#"""
        These are harness facts; they move no requirement row. (sequences 18716–18788).
        """#).docListItem()

        DocMarkdown(#"""
        These are packaging-composition facts, not release acceptance. (sequences 18716–18788).
        """#).docListItem()

        DocMarkdown(#"""
        These are fixed-storage/no-scan scale guards, not the release performance gate. (sequences 18540–18572).
        """#).docListItem()

        DocMarkdown(#"""
        These are host scale guards for the fixed-storage/no-scan contract, not the release performance gate. (sequences 18487–18509).
        """#).docListItem()

        DocMarkdown(#"""
        These remain host, emulator, compile-gate and release-tooling development evidence, not release acceptance evidence. (sequences 17966–17985).
        """#).docListItem()

        DocMarkdown(#"""
        These remain host, emulator, compile-gate and release-tooling development evidence, not release acceptance evidence. (sequences 17943–17965).
        """#).docListItem()

        DocMarkdown(#"""
        These remain host, emulator, compile-gate and release-tooling development evidence, not release acceptance evidence. (sequences 17900–17942).
        """#).docListItem()

        DocMarkdown(#"""
        These remain host, emulator, compile-gate and release-tooling development evidence, not release acceptance evidence. (sequences 17880–17899).
        """#).docListItem()

        DocMarkdown(#"""
        These remain host, emulator and driver-contract development gates, not release acceptance evidence. (sequences 17865–17879).
        """#).docListItem()

        DocMarkdown(#"""
        These remain development, host/emulator and release-automation gates, not release acceptance evidence. (sequences 17837–17864).
        """#).docListItem()

        DocMarkdown(#"""
        These remain development and host/emulator gates, not release acceptance evidence. (sequences 17816–17836).
        """#).docListItem()

        DocMarkdown(#"""
        These remain development and host/emulator gates, not release acceptance evidence. (sequences 17697–17815).
        """#).docListItem()

        DocMarkdown(#"""
        These remain development and host/emulator gates, not release acceptance evidence. (sequences 17645–17696).
        """#).docListItem()

        DocMarkdown(#"""
        These remain development and host/emulator gates, not release acceptance evidence. (sequences 17593–17644).
        """#).docListItem()

        DocMarkdown(#"""
        These remain development and host/emulator gates, not release acceptance evidence. (sequences 17543–17592).
        """#).docListItem()

        DocMarkdown(#"""
        These are development gates, not acceptance evidence. (sequences 17489–17542).
        """#).docListItem()

        DocMarkdown("Not machine behaviour or machine contracts").docHeading(1).tocID("not-machine-behaviour-or-machine-contracts")

        DocMarkdown(#"""
        These sentences separate harness wiring, hygiene and correction work from new machine behaviour or machine contracts.
        """#)

        DocMarkdown(#"""
        These are evidence hygiene and compile-profile facts, not additional machine behavior. (sequences 19105–19160).
        """#).docListItem()

        DocMarkdown(#"""
        This strengthens evidence hygiene without adding a runtime verdict. (sequences 19053–19104).
        """#).docListItem()

        DocMarkdown(#"""
        This keeps asynchronous notification and later `qThreadStopInfo` evidence the same without manufacturing a trap on every CPU. (sequences 18947–18995).
        """#).docListItem()

        DocMarkdown(#"""
        These are harness wiring corrections, not new machine contracts. (sequences 18947–18995).
        """#).docListItem()

        DocMarkdown(#"""
        These are wiring and missing-evidence corrections, not new machine contracts. (sequences 18863–18946).
        """#).docListItem()

        DocMarkdown(#"""
        These are validation supply-chain and cost controls, not machine behavior evidence. (sequences 18573–18648).
        """#).docListItem()

        DocMarkdown(#"""
        These changes improve evidence selection and reproducibility accounting; they are not machine behavior evidence. (sequences 18510–18539).
        """#).docListItem()

        DocMarkdown(#"""
        This is validation-infrastructure resilience, not machine behavior evidence. (sequences 18487–18509).
        """#).docListItem()

    }
}
