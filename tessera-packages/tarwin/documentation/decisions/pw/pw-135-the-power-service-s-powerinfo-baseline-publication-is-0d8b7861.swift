import DocKit

/// DocKit conversion of `PW-135` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-135 — The power service's PowerInfo baseline publication is Power.publishInfo(power, packed…", path: "tarwin/decisions/pw/pw-135-the-power-service-s-powerinfo-baseline-publication-is-0d8b7861")
enum DecisionPW135ThePowerServiceSPowerinfoBaseline0D8B7861 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The power service's PowerInfo baseline publication is `Power.publishInfo(power, packed, times, rates)` in bank `0x10980` of the train-private index (`tarwin-syscall/extensions.txt`, a bank of its own so the earlier Power numbers never move), six words meeting x64's call limit: percent low and power state high in the first word, external supply low and low-power high in the second, the time-to-empty and time-to-full words, and draw milliwatts low with GPU throttle high in the last. The kernel side is `KernelPowerPage` (`tarwin-power/power-kernel`): the caller-pinned `PowerPageWriter` over the composition's page memory, published through its own leaf lock. `PowerPageWriter.publishServiceState` is the service's revision of the record, exactly the inverse of PW-129's thermal revision: it substitutes the service's facts and preserves the kernel's thermal band and CPU throttle, so neither producer can erase the other's fields. The kernel stamps the publication's Boot-clock instant itself and, before the first valid baseline, stamps the thermal state in force read from the thermal space rather than anything the service states; the CPU throttle of a first baseline is zero until the thermal policy's first revision. An out-of-range field — a percentage above 100 that is not the unknown value, a state or supply above 4, a low-power word above 1 or a GPU throttle above 100 — is `InvalidArgument` and changes nothing, and the handle check is PW-110's. The composition's `powerInfoPublished` machine requirement is the publication hook: it runs under the page's leaf lock, bounded and non-sleeping, and what it wakes is the composition's.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        16-libtessera.md section 18 has the power service publish the shared PowerInfo page, but the page is kernel memory read-only to its clients and PW-129 already made the kernel's thermal policy a second producer of the same record through the one serialized writer. Without a call the service had no way to publish at all: direct write access for the service would be the two-producer race PW-129 rejected, so the service's facts cross the wire and the one kernel writer publishes both halves. Stamping the band and the clock in the kernel keeps a compromised or mistaken service from lying about the thermal state or the page's freshness. Rejected alternatives: letting the service write the page memory itself, because two writers tear the sequence and erase each other's fields; carrying the band, CPU throttle or a clock reading on the wire, because the service does not own them; a whole-record publish even for the first baseline, because the service would have to invent thermal fields; and numbers in an earlier power bank, because the index sorts banks by name and existing numbers would move. Tests: `PowerPublishInfoCallTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 220, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
