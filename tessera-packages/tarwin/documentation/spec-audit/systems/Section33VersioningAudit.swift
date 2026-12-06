import DocKit

/// Specification audit for §33, Versioning. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 34238–34489.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§33 Versioning — Mechanism", path: "tarwin/spec-audit/systems/33-versioning")
enum Section33VersioningAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 34238–34489. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "34238-34489")
            .docAttribute("audit-source-sha256", "2828056f971c51196139a6c95e31fbcc3f548f36c7fabb730061f6b9ccccdf6a")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16161 (the change of 15982; read, not run), §33.5. UP-064 is now
          central: a deprecated hypervisor declaration remains directly resolvable for
          at least four years after deprecation and only then resolves through the
          compatibility shim, with the exact transition version declared and validated
          rather than inferred. The corresponding implementation was already folded
          when it landed; this sequence repairs the central evidence record. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "34240-34246")

        DocMarkdown(#"""
        Folded at 15526 (the change of 15415; read, not run), §33. The
          deprecated hypervisor declarations are versioned: a hypervisor-domain
          declaration's availability is answered per introduction train and
          client (`tarwin-update/Sources/TarwinUpdateVersion/Versioning.swift:404`
          to `:429`), so a train's private hypervisor interfaces retire on the
          train rather than on ad-hoc flags. Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "34248-34253")

        DocMarkdown(#"""
        `tarwin-update/Sources/TarwinUpdate/Versioning.swift` holds the rules as
          functions: rule 1 train order and `YY.M.W` text (`TarwinTrainVersion`);
          rule 2 LibTessera admitted only with the train's own system-call table
          (`admitLibTessera`); rule 3 the twelve-version Driver API window
          (`DriverAPIWindow`, `driverBlocking`, UP-006); rule 4 the 52-train window
          and block admission (`TrainWindow`, `admitBootBlock`); rule 5
          (`hypervisorDeclarationAvailable`, UP-016).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "34255-34261")

        DocMarkdown(#"""
        Rule 3 at driver launch:
          `tarwin-device/Sources/TarwinDeviceKit/Launch.swift:61`. Rule 4 in the
          boot package: `tarwin-boot/Sources/TarwinBoot/TrainWindow.swift:39`; the
          linked kernel checks the handed-off block's train in its bootstrap
          (IM-012). Rule 6: [`TARWIN-CHANGES.md`](../TARWIN-CHANGES.md), validated
          by `tarwin-update/Sources/TarwinUpdate/ChangeLog.swift` (`checkChangeLog`,
          UP-015).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "34262-34268")

        DocMarkdown(#"""
        Gaps: the 52-train window exists twice (`tarwin-boot` and
          `tarwin-update`); `VersioningTests`
          (`bootBlockAdmissionAgreesWithTheBootDecoderOnRealBlocks`) checks that
          the two admit the same producers. `admitLibTessera` is not
          called by the loader or the system-call entry. `checkChangeLog` runs on `TARWIN-CHANGES.md` through
          `tarwin-update/Sources/tarwin-changes-check` (UP-025), but no train build
          invokes that tool yet. Rechecked at 2464: outside
          tests, `admitLibTessera`, `admitBootBlock` and `checkChangeLog`
          (`Versioning.swift:289`, `:178`, `ChangeLog.swift:65`) are called only
          by the package's benchmark
          (`tarwin-update/Sources/tarwin-update-bench/main.swift:192`, `:245`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "34269-34279")

        DocMarkdown(#"""
        Re-read clause by clause at 3564, caller by caller. The entries above
          stand; the searches were repeated (outside tests `admitLibTessera`,
          `DriverAPIWindow`, `driverBlocking` and
          `hypervisorDeclarationAvailable` are named by no source but
          `Versioning.swift` itself; `admitBootBlock` and `checkChangeLog` by
          the benchmark and, for the second, `tarwin-changes-check`). Added:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "34280-34285")

        DocMarkdown(#"""
        **Gap, rule 1** ("Tarwin carries the train's version"): the kernel's
            train exists twice in a build and nothing joins the two.
            `build-kernel.sh` takes the train as its third argument
            (`tessera/build/tarwin-kernel/build-kernel.sh:25`, default 26.11.1)
            and gives it to the image linker for the image header (`:288`,
            `--train`). The code's train is a source constant,
            `TarwinTrainVersion.current`
            (`tarwin-boot/Sources/TarwinBoot/TrainWindow.swift:24`: year 26,
            month 11, week 1), and that constant is what the bootstrap compares
            a handoff with (`Sources/TarwinKernel/Bootstrap.swift:37`). No
            source of `tessera/build/tarwin-kernel` passes the argument to the
            compile. So a kernel built as any train but the first carries one
            train in its header and judges boot blocks as another. Read, not
            built with a second train.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "34286-34299")

        DocMarkdown(#"""
        **Gap, rule 4** ("The kernel of train T accepts blocks from
            `tarboot` and from kernels of the 52 trains ending at T"): the
            linked kernel accepts one train. `decodeHandoff`
            (`Bootstrap.swift:29`, "accept only a producer of this kernel's
            train") calls `bootTrainAccepted` with a history of one element,
            the current train itself (`:39` to `:42`). `validBootTrainWindow`
            (`TrainWindow.swift:39`) takes the window as a list the caller
            supplies ("explicit rather than recomputed from calendar
            arithmetic") and no source holds or builds a list of approved
            trains: the kernel image has no such table and the train manifest
            of section 29 carries none to it. At the first train the two agree,
            since 26.11.1 has no predecessor; from the second train on, a soft
            reboot from the previous train's kernel (§29.3) would be refused by
            the kernel it enters. The second implementation of the window
            (`tarwin-update`, `TrainWindow`, `Versioning.swift:81`) is still
            reached only by the benchmark.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "34300-34315")

        DocMarkdown(#"""
        Rule 2: as recorded. What a kernel does with a LibTessera of another
            train is not decided in any composition, because none loads one.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "34316-34317")

        DocMarkdown(#"""
        Rule 3: the window is checked in the hosted DeviceKit model's
            launch plan (`tarwin-device/Sources/TarwinDeviceKit/Launch.swift:132`,
            `driverAPIOutsideWindow`). DeviceKit.md 19.2 has "the twelve Driver
            API versions ending with its own month" and "The manager and the
            kernel implement every version in the window"; one Driver API
            version exists (26.11, `DriverAPIVersion.first`,
            `Versioning.swift:208`), so there is nothing yet for a kernel to
            bridge and the rule is untested beyond the admission arithmetic.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "34318-34325")

        DocMarkdown(#"""
        Rule 5: as recorded; no hypervisor call provider is in a kernel that
            serves a process (section 23), so nothing consults
            `hypervisorDeclarationAvailable`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "34326-34328")

        DocMarkdown(#"""
        **Rule 6, defect in the record at 3564.**
            [`TARWIN-CHANGES.md`](../TARWIN-CHANGES.md) has one entry, 26.11.1,
            with the nine headings at line starts (`Additions` `:7`, `Removals`
            `:9`, `Semantic changes` `:11`, `Encoding changes` `:37`,
            `Producer notes` `:88`, `System calls` `:95`, `Driver API` `:97`,
            `Boot protocol` `:99`, `Security` `:103`; counted by script, the
            checker not built). Two damages, neither of which `checkChangeLog`
            looks for, since it reads headings only (`ChangeLog.swift`):
            line 233 is 221 zero bytes, on main since sequence 3010 (found by
            reading the file at each sequence between 2983 and 3028; the change
            of 3010 added the paragraph that follows it), and line 51 joins two
            paragraphs mid-sentence ("Probe images are one canonical ELF64
            container with an exact signed A panic record's log and trace tails
            are now read from the live rings"), there since before 2700. The
            file is the packages' record, not this audit's; both are for its
            writers to repair. The zero bytes make text tools treat the file
            as binary.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "34329-34345")

        DocMarkdown(#"""
        Rule 6 at 3607: the zero bytes are gone. The file had them up to
            sequence 3604 and has none from 3605 (counted at 3575, 3605 and
            3607); the entry has 9 headings at the same lines and the file is
            text again. The joined paragraphs of line 51 are still there.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "34346-34349")

        DocMarkdown(#"""
        Rule 6 at 3706 (UP-038, folded at 3717; read, tests not run): a
            train manifest is signed only with a change log that records its
            train. `TrainSigningIdentity.sign(manifest:changes:)`
            (`tarwin-update/Sources/TarwinTrainSigning/TrainSigning.swift:223`)
            decodes the manifest, runs `checkChangeLog` on the log's bytes for
            the train the manifest names and returns `.changeLog(finding)`
            without signing unless the log conforms; the form without a log is
            gone. This answers "no train build invokes that tool" above where a
            train is published. **Gap that remains:** outside the tests the
            callers of `sign` are the benchmark and the soft-reboot probe's
            train (`tarwin-update/Sources/tarwin-probe-train/main.swift:109`),
            which build a log of nine headings saying "none" for a train they
            invent; no build signs a train with
            [`TARWIN-CHANGES.md`](../TARWIN-CHANGES.md). The file at 3717: one
            entry, 26.11.1, the nine headings at lines 7, 9, 11, 37, 88, 95,
            97, 99 and 103, no zero byte, and the joined paragraphs of line 51
            still there.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "34350-34366")

        DocMarkdown(#"""
        Rule 6 cites "the headings of TIR.md section 24.8". `TIR.md` is not
            in the roadmap folder (open question 1), so the five headings the
            checker takes from it (`ChangeLog.swift`, `ChangeLogHeading`)
            cannot be compared with their source here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "34367-34370")

        DocMarkdown(#"""
        Folded at 4111 (UP-039, the change of 3982; read, tests not run),
          §33.1 and §33.4: the window of trains now has a source.
          `changeLogTrainWindow` derives the up-to-52 trains ending at T from
          the entries of `TARWIN-CHANGES.md`, and the build-tool plugin
          `RunningTrain` (`tarwin-update/Plugins/RunningTrain`, tool
          `Sources/tarwin-train-window`) generates `runningTrainWindow` in every
          build of `TarwinUpdate`; `admitRunningBootBlock` judges a block with
          it. **The gap of rule 4 above stands for the linked kernel:** none of
          the three names has a user outside `tarwin-update`, `TarwinUpdate` is
          a SwiftPM build and the kernel image is made by `build-kernel.sh`,
          and `decodeHandoff` still passes a history of one train
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:39`
          to `:41`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "34371-34383")

        DocMarkdown(#"""
        Re-read clause by clause at 10198, caller by caller, last re-read at
          3564. Run here on the workspace at 10198: `tarwin-changes-check
          26.11.1` ("1 train entries, 26.11.1 is complete"),
          `tarwin-train-window --print` (26.11.1), and `ChangeLogTests`,
          `TrainSigningChangeLogTests`, `TrainChangeLogConformance`,
          `RunningTrainTests`, `ChangeLogWindowTests` and `VersioningTests` of
          `tarwin-update` (29 tests, all passing). Not built: the kernel image
          and the recovery boot set. The status word stands. The paths above
          are out of date: `Versioning.swift` and `ChangeLog.swift` are now in
          `tarwin-update/Sources/TarwinUpdateVersion/` (`admitBootBlock`
          `Versioning.swift:201`, `DriverAPIWindow` `:239`, `driverBlocking`
          `:278`, `SystemCallInterface` `:291`, `admitLibTessera` `:312`,
          `hypervisorDeclarationAvailable` `:339`; `checkChangeLog`
          `ChangeLog.swift:65`, `changeLogTrainWindow` `:175`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "34385-34398")

        DocMarkdown(#"""
        **Rule 1, gap stands.** `build-kernel.sh` still gives its train
            argument to the image linker only
            (`tessera/build/tarwin-kernel/build-kernel.sh:28`, `:427`) and the
            bootstrap still compares a handoff with the source constant
            (`Sources/TarwinKernel/Bootstrap.swift:37`,
            `tarwin-boot/Sources/TarwinBoot/TrainWindow.swift:24`). The SwiftPM
            side is joined: `RunningTrainTests`
            (`theBootPackageAndTheBuildAreTheSameTrain`) holds the constant to
            the newest train of `TARWIN-CHANGES.md`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "34399-34407")

        DocMarkdown(#"""
        **Rule 2, closed in part.** The statement "`admitLibTessera` is
            named by no source but `Versioning.swift` itself" still holds, but
            the interface it judges now has a use: a train manifest carries the
            digest of the train's system-call table
            (`tarwin-update/Sources/TarwinUpdate/TrainManifest.swift:52`,
            `:62`), the digest of the running table is generated from
            `tarwin-syscall`'s call numbers (`tarwin-call-table-digest`), and
            `updatePath` activates a system image live only when the manifest's
            table is the running one (`UpdatePath.swift:74`; section 29). **Gap
            that remains:** no loader and no system-call entry compares a
            LibTessera image's train or table with the kernel's, so a process
            linked with another train's LibTessera would be served.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "34408-34419")

        DocMarkdown(#"""
        **Rule 3, closed in part.** `driverBlocking` is now called where a
            train is verified for installing
            (`tarwin-update/Sources/TarwinUpdate/TrainInstall.swift:202`,
            `.driverBlocks`), over the DeviceKit manager's required drivers
            (`TarwinUpdateDrivers/RequiredDrivers.swift:29`; section 29), and
            the launch plan's check is at
            `tarwin-device/Sources/TarwinDeviceKit/Launch.swift:131`. **Finding:**
            the window exists twice, as the 52-train window does.
            `DriverAPIVersion` is a type of `tarwin-device`
            (`Values.swift:91`, `withinWindow(endingAt:)` `:117`,
            `admitDriverAPI` `Versioning.swift:15`) and another of
            `tarwin-update` (`DriverAPIWindow.supports`); `RequiredDrivers.swift:55`
            converts one to the other. Both state the twelve versions ending
            with a train's own month, and neither is tested against the other.
            One Driver API version still exists (26.11), so "A kernel supports
            every Driver API version within" the window has nothing to bridge.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "34420-34435")

        DocMarkdown(#"""
        **Rule 4, gap stands for every kernel that is linked.** The
            statement above that the train manifest "carries none" is out of
            date: the manifest carries the window (`TrainManifest.swift:11`,
            `:43`, 1 to 52 trains), a train is signed only when that window is
            the one its change log gives (`TarwinTrainSigning/TrainSigning.swift:251`),
            `updatePath` chooses a soft reboot only when the window holds the
            running kernel's train (`UpdatePath.swift:78`), and the arrival
            checks take `runningTrainWindow` by default
            (`TarwinUpdateAuthority/SoftRebootArrival.swift:134`,
            `TarwinUpdateHosted/HostedSoftReboot.swift:358`). Outside the tests
            the second is called by the benchmark only
            (`tarwin-update-bench/main.swift:1098`). The linked kernel still
            passes a history of one train (`Bootstrap.swift:39` to `:41`), and
            so does the recovery kernel
            (`tarwin-panic/recovery/RecoveryBootSet/Kernel.swift:22`, not
            recorded before), although the recovery build generates the window
            source and compiles it in
            (`tarwin-panic/recovery/embedded-modules.sh:19`, `:61`). At the
            first train the one-train history and the window are equal.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "34436-34454")

        DocMarkdown(#"""
        Rule 5: as recorded. `hypervisorDeclarationAvailable` and
            `hypervisorClientSupported` (`Versioning.swift:348`) are named by
            no source but their own file.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "34455-34457")

        DocMarkdown(#"""
        Rule 6: `TARWIN-CHANGES.md` has 465 lines at 10241 and one entry, 26.11.1,
            with the nine headings at lines 7, 9, 11, 37, 88, 95, 97, 99 and
            103 and no zero byte; the joined paragraphs of line 51 are still
            there. The gap stands: outside the tests `sign(manifest:changes:)`
            is still reached with an invented log only, and no build of a
            kernel image or of a boot set runs `tarwin-changes-check`
            (searched for by name in every `.sh`, `.swift` and `.md` file
            under `tessera-packages`: the package's own sources, README and
            decisions only).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "34458-34466")

        DocMarkdown(#"""
        Folded at 14533 (the change of 14506, UP-061; read, not run):
          `newestChangeLogTrain`
          (`tarwin-update/Sources/TarwinUpdateVersion/ChangeLog.swift:153`) uses
          §33.6's single ordering when the build does not name a train. Once the
          second recorded train is older than the first, the first is answered
          without reading the trains below it; when the second is newer, the log is
          read to its end because an oldest-first log's answer is its last entry.
          The function is used by `tarwin-train-window`
          (`Sources/tarwin-train-window/main.swift:54`), whose generated
          `runningTrainWindow` is still derived by UP-039's
          `changeLogTrainWindow`; `checkChangeLog` remains the whole-log
          conformance judgement. The behavior tests are `ChangeLogWindowTests` in
          `tests/TarwinUpdateTests/TrainWindowSourceTests.swift`, and the benchmark
          measures newest-train lookup and window derivation for newest-first and
          oldest-first logs of 52 and 3,400 entries
          (`Sources/tarwin-update-bench/main.swift:412` to `:424`). This closes the
          history-long newest-train scan for a conforming newest-first release log
          in the build tool. It does not close the section's standing gaps: the linked
          kernel still admits a one-train history, the recovery kernel does the
          same, no train build signs with the real `TARWIN-CHANGES.md`, and the
          conformance judgement is not run by the kernel or boot-set build. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "34468-34489")

    }
}
