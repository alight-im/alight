import DocKit

/// Measured-boot architecture of the TVMM virtual TPM, including the exact
/// command profile and the boundary between immutable machine configuration
/// and guest-mutable stopped state.
@DocPage(title: "TVMM measured boot", path: "tarwin/tvmm/measured-boot")
enum TVMMMeasuredBoot {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Every KVM-hosted reference machine has a bounded virtual TPM 2.0 behind the TIS FIFO window at 0xFED40000. x64 firmware publishes it through a TPM2 table and an MSFT0101 device; Tarwin's boot-information block names the same log memory. The device exists for measured boot, not as a general cryptographic coprocessor. Its profile is intentionally small enough that every command, authorization boundary and snapshot byte can be tested exactly.
        """#)

        DocText("Implemented command profile").docHeading(1).tocID("command-profile")

        DocText(#"""
        The TPM implements startup and shutdown state control, self-test and test-result reporting, capability discovery, TPM-controlled random bytes, monotonic clock reading, SHA-256 PCR read and extend, PCR event, locality-zero PCR reset, one-shot SHA-256 hashing for the NULL hierarchy, NV public-area discovery, ordinary and counter NV read/write/increment, authorized NV read/write locking and the preprovisioned authorization rules of those indexes. Unsupported commands fail as unsupported command codes; they are never approximated by host utilities.
        """#)

        DocText(#"""
        TPM2_PCR_Event follows the TPM reference contract: the TPM itself hashes the event bytes for each implemented PCR bank rather than trusting caller-supplied digest bytes. With TVMM's one SHA-256 bank the response contains exactly that digest. Selecting TPM_RH_NULL hashes without extending, while selecting a PCR both returns the digest and extends it. This prevents a caller from claiming that arbitrary bytes were the hash of a different event.
        """#)

        DocText(#"""
        TPM2_PCR_Reset honours the PC Client locality-zero reset matrix exposed by the TIS transport. Debug PCR 16 and application PCR 23 reset to zero. Static RTM PCRs and the dynamic-locality PCRs do not reset at locality zero, so a guest cannot erase the static boot measurements after they have been extended.
        """#)

        DocText(#"""
        TPM2_Hash accepts data bounded by the TPM's digest-buffer limit and hashes it with SHA-256. TPM_RH_NULL and data beginning with the TPM generated-value prefix receive the architectural empty ticket. Owner, endorsement and platform hierarchy requests receive a real HMAC-SHA256 hash-check ticket using VM-scoped proof state generated once from host entropy; those proofs become stopped TPM state because tickets issued before migration must remain verifiable afterwards. TPM2_GetTestResult reports needs-test until TPM2_SelfTest has executed and success afterwards; there is no hidden partial-test state.
        """#)

        DocText(#"""
        TPM2_ClockRead returns the architectural TPMS_TIME_INFO whole: uptime since the _TPM_Init power/reset boundary (including time before the following Startup), then the powered Clock, resetCount, restartCount and safe. Both time values are VM-local monotonic milliseconds, not host wall-clock time. The Linux backend supplies CLOCK_MONOTONIC as an explicit machine input and the device keeps independent logical anchors so migration between host clock epochs cannot reinterpret either epoch as guest evidence. A backwards or saturating clock latches safe off rather than letting evidence retreat; there is no ClockSet command in the profile, so the guest cannot move the evidence clock itself.
        """#)

        DocText("Measurements and event log").docHeading(1).tocID("measurements")

        DocText(#"""
        Direct-boot measurements are crypto-agile TCG EV_IPL events in one SHA-256 bank. The log occupies the second half of the x64 firmware-table extent, while ACPI tables are bounded to the first half. The TPM2 revision-4 LAML and LASA fields name the exact log extent and the Tarwin boot-information block names the same memory, so firmware and Tarwin cannot disagree about coverage. Device-tree direct boot cannot hide the log inside ACPI bytes, so its installer owns a separate machine-reserved event-log extent, zeroes it as boot state, writes the log once and publishes that extent in the handoff; a caller-supplied conflicting log address is refused before mutation.
        """#)

        DocText(#"""
        Tarwin direct boot records the boot set and boot configuration under tarboot's object labels. Linux direct boot records the kernel, initrd and command line in extension order. Measurement failure is layout failure: TVMM never publishes a partial log as though it were complete. PCRs 8 and 9 are extended as tarboot extends them, making the virtual machine's evidence comparable with the boot chain it is standing in for.
        """#)

        DocText("Ownership and authorization").docHeading(1).tocID("ownership")

        DocText(#"""
        Host entropy and platform authorization are machine inputs. The TPM never synthesizes either one. Random output is bounded to the SHA-256 digest size and asks the entropy source only for bytes it can return. NV indexes are preprovisioned as part of VM image configuration; runtime define and undefine are outside the profile because they would create persistent state the snapshot composition did not admit. Ordinary and counter indexes carry explicit ordinary/platform authorization attributes, write-all rules and lock bits, and passwords compare in constant-time shape independent of byte value. NV_WriteLock and NV_ReadLock execute only after the same authorization check as the operation being locked; repeated locking is a successful no-op, while an index without the corresponding write-define, write-until-restart or read-until-restart attribute refuses rather than acquiring a host-invented lock.
        """#)

        DocText(#"""
        Startup(CLEAR) is the virtual chip's reset boundary for non-volatile state as well as for PCRs. Write/read locks declared until restart reopen, clear-at-restart indexes return to unwritten zeroed contents, and persistent lock bits or ordinary contents remain unchanged. Shutdown is deliberately not that boundary: a guest cannot use a shutdown command to unlock storage or erase measurements.
        """#)

        DocText(#"""
        TPM2_Shutdown is not a machine reset. Shutdown(STATE) saves PCRs for the next Startup(STATE), while Shutdown(CLEAR) discards them, but neither operation lets the guest execute Startup again. The machine owner has an explicit TPM reset entry point for the architectural _TPM_Init boundary; it detaches the FIFO transport, makes the TPM uninitialized, advances resetCount, restarts uptime there and permits the next Startup to select CLEAR or STATE. This closes the otherwise obvious attack in which a guest reboots only the TPM and presents a different boot history.
        """#)

        DocText("Stopped state").docHeading(1).tocID("stopped-state")

        DocText(#"""
        The TPM stopped-state record carries only guest-mutable state: whether Startup completed, whether SelfTest completed, the PCR update counter, all PCR banks, PCRs saved by Shutdown(STATE), the logical uptime and powered clock values, their latched safe indication and reset/restart counters, hash-check proof state, and each preprovisioned NV index's attributes and contents. The index inventory, initial authorization and platform authorization are machine configuration and are not restored from untrusted record bytes. Restore validates the complete record before changing the live device; a mismatched inventory or malformed index leaves the TPM untouched. The serialized clock and uptime are the logical values at capture; restore re-anchors both to the destination host's monotonic clock so different host epochs cannot move TPM time by their offset.
        """#)

        DocText(#"""
        The TIS FIFO transport state is part of the machine's stopped state beside the core TPM state. It preserves locality-zero access, command reception and response delivery so a restored machine does not reinterpret half of a command or drop a completion edge. Host entropy is not serialized: fresh randomness must come from the restoring machine's own VM-scoped source.
        """#)
    }
}
