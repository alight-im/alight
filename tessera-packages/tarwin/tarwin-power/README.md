# tarwin-power

Power dependency ordering and rollback for suspend, power-off and restart, architecture terminal-power ports for PSCI, ACPI and SBI system power, explicit secondary-CPU/memory-self-refresh/boot-CPU idle sequencing, finite attributed wake locks with indexed expiry, device-scope lookup and constant-time system admission, fixed-size wake filters with explicit suspend arming lifecycle, process-surviving scheduled wakes, ACPI Time and Alarm device capability/timer/real-time evidence and periodic connected-standby maintenance wakeups, provenanced thermal-zone registration/freshness evaluation, bounded firmware thermal polling, thermal bands and scheduler throttling policy, per-CPU idle states from firmware tables for the idle governor and for suspend with per-state residency, validated devicetree clock, fixed/factor-clock-rate decoding, GPIO-controlled clock evidence and exact basic-clock-chain resolution, devicetree battery/power-supply evidence with exact temperature-selected voltage/capacity and resistance interpolation, voltage-drop correction evidence and supplier topology, reset, power-domain, regulator, thermal-cooling, operating-point dependency, hardware-variant operating-point filtering, energy-model projection and frequency-actuator formation and power-domain idle-state links plus operating constraints, exact ACPI idle-dependency (`_CSD`), root idle-resource-dependency (`_RDI`) evidence with serialized runtime admission accounting and thermal-basis (`_RTV`/`_NTT`) evidence, exact compatible-ID-aware ACPI power-device identification, exact devicetree/ACPI wake-capability, console-button/fixed-PM1-event, control-method lid status evidence, fixed general-purpose-event block, exact fixed-event sleep-wake preparation, entry, outcome classification, wake-cause readback, per-assertion runtime dispatch, embedded legacy and hardware-reduced sleep-cycle access ports and syscon power-off/restart and GPIO power-off firmware evidence, exact ACPI device power-resource, state-constraint, enumeration/reset-resource, fixed ACPI Smart Battery threshold evidence, control-method battery, Smart Battery subsystem/host-controller and power-source firmware evidence, control-method battery operating-system capability negotiation, battery event routing and static-information re-evaluation, power-source event routing and information re-evaluation, power-meter event routing and capability re-evaluation, exact ACPI fan-device capability/performance-state evidence with simple-or-advanced control classification, processor-aggregator utilization-request evidence, exact `_OST` idle-status reporting and processor error-polling (`_PPE`) evidence, validated runtime ACPI device/power-resource control and system-power transition surfaces, exact ACPI general-purpose-event and wake-method binding, exact package-form wake-event spaces, interrupt-signaled Generic Event Device evidence and handler invocation, GPIO-signaled event descriptor/pin evidence and handler invocation, fixed-capacity deferred runtime ACPI event intake and invocation plus descriptor-indexed GPIO trigger resolution, complete ACPI collaborative-performance-control evidence and exact feedback/autonomous-control arithmetic, fixed PCC shared-memory/register transaction arithmetic, serialized channel ownership and exact batched CPPC read/write ordering, runtime `_CPC` re-evaluation, validated exact-frequency CPU energy models, and energy accounting. Scale benchmarks cover wake-lock acquisition/release and capacity-independent expiry, device-scope queries, snapshots and final close, wake-source activation, capacity-independent sleep programming and owner teardown, wake-alarm scheduling, periodic rearming and audit, thermal-zone operations, owner teardown and capacity-independent evaluation, ACPI idle-dependency decoding/binding and capacity-independent domain-membership lookup, firmware wake decoding, idle-resource-dependency decoding and capacity-independent runtime retention, processor-error-polling scan, syscon/GPIO system-power decoding, terminal-handler chain formation, basic-clock decoding/resolution, GPIO-controlled-clock decoding, power-supply decoding and battery lookup, and operating-point dependency decoding, energy, exact-frequency CPU-model lookup and boot normalization, thermal-reservation, power-page, battery-usage scan and suspend-transaction hot paths. No physical suspend/resume endurance result.

Run `swiftq run swift test --filter TarwinPowerTests` on macOS. For object-only checks, run `SWIFTC=swiftc sh check-energy-profile.sh` (the complete package and its scheduler boundary as non-allocating Embedded Swift, plus focused energy/wake profiles on three ISAs) or `../tarwin-device/check-profile.sh "$PWD"` for the shared dependency-light profile. The package's profile and Embedded-object checks source `swiftq.sh` and submit every compiler invocation through `swiftq` (`TARWIN_SWIFTQ` names the queue command when it is not on `PATH`). Host tests and cross-compiled objects do not demonstrate a booted Tarwin kernel.

### System power state

`SystemPowerStateMachine` holds the state of Tarwin §26.1 (Running, Suspend-to-idle, Connected standby, Off; there is no hibernation state). Call `beginSleep` when `SystemSleep.admit` admits a cycle and `finishSleep` with the `SleepExit` the cycle finished with; each returns the `PowerStateEvent` to write to the kernel trace ring (`traceSubject` and `traceValue`, or `tracePrevious` and `traceNext` for the trace rings' typed power event) and `finishSleep` also returns what follows. Suspend-to-idle always resumes to Running. Connected standby stays one state across its maintenance wake-ups: a wake timer or matching network packet returns `.maintain(until:)`, a return without a wake cause returns `.reenter` up to the platform's limit, and a device interrupt, a policy change or a refusal returns `.resumed`. `maintenanceOverdue` says when a maintenance interval has used its budget; `leaveStandby` ends standby when input arrives while the machine is already awake. `residency(at:)` reports Boot-time spent per state and phase and the wake, refusal and spurious-return counts for the power service. The budget and the spurious limit come from the platform's `StandbyPolicy`; without one, connected standby is never entered.

### Suspend and wake

Construct one `SystemSleep` with the current generation's validated dependency graph, a pinned `WakeGate` and the platform's connected-standby capability. Plane validation writes the topological order into caller-pinned fixed storage using separate caller-pinned scratch; neither validation nor a later transaction allocates. Connected standby is admitted only when that mobile-platform capability is present and the caller proves a live future periodic maintenance wake by generationed ID in the serialized WakeAlarms registry; a missing or one-shot registration is unsupported and an already due maintenance wake blocks admission until drained. There is no hibernation mode. Under the power-policy/topology lock, expire Boot-time wake locks and admit a cycle only when no system-scoped process wake lock prevents it. The same admission consumes the folded `OneShotTimers.nextWake(preparingSleep: true)` plan and exact `systemSleepAdmission` result for ordinary timer queues: a wake instant already reached must be drained first, `.unavailable` refuses entry because deep idle cannot silently drop a wake source, and a monotonic wake-source timer is a temporary inhibitor because no independent low-power alarm can carry a clock stopped by sleep. `WakeAlarms.sleepWakePlan` folds that ordinary plan with process-surviving power alarms into the single nearest Boot-clock instant used for admission. SystemSleep retains that exact value with the admitted token and passes it unchanged to the platform parking primitive, which programs its independent low-power wake alarm from it and treats an instant already reached by park time as an immediate wake; no suspend entry accepts or recomputes a separate wake program. Publish the issued token before releasing the lock. Later lock, topology or policy changes must signal that token before taking effect or defer until recovery. Do not reuse a gate's storage while any source can still reference it.

Arm registered hardware sources for the selected idle/connected-standby mode through `WakeSourceRegistry.armForSleep`, checking for already pending interrupts and due timers before returning. That fixed-storage composer arms only enabled live registrations, rolls a refused prefix back in reverse order, and marks exactly what was armed so resume disarm retries cannot lose armed hardware. The armed registrations also form an intrusive list, so rollback, resume disarm and serialized recovery retries follow only platform work still owed rather than unrelated live registrations that were disabled or deselected. A registration already armed for suspend cannot be unregistered or reconfigured until platform disarm; mandatory process teardown is deferred until that disarm so the machine never drops the registration needed to validate its own pending wake. Only the trusted controller for a wake-capable interrupt, wake timer, or registered matching network pattern may signal the gate. Wake-source registrations live in caller-pinned fixed slots with generationed IDs, an intrusive live-registration list for arming and audit, and intrusive owner hash buckets for process teardown; interrupts and network patterns must name their wake-capable device, while a timer may use device zero because a timer object is itself the wake source. Network patterns are inline fixed 128-byte prefix filters whose construction rejects negative offsets, empty or overlong patterns, mismatched masks and masks with no significant bits. IRQ-side activation is direct-index and allocation-free, and gate publication is an atomic operation: only the first cause wins and old tokens cannot signal a later cycle. The platform park primitive must pair its final armed check with a persistent kick (not a bare check followed by sleep).

`WakeAlarms` is the fixed backing for `Power.scheduleWake`: Boot-time one-shot alarms with exact process attribution and the validated destination port/completion key, caller-visible cancellation keys, deadline-order bounded delivery, and a separate earliest-window-end heap the platform programs as the low-power wake alarm. The same backing has a kernel-internal periodic form for connected-standby maintenance: its cancellation identity survives every expiration, missed periods coalesce to the next future boundary, and delivery reinserts the live alarm before reporting the due wake, so a long sleep cannot create an unbounded completion backlog. SystemSleep validates that exact periodic registration directly at admission rather than scanning the alarm queue or trusting a boolean composition claim. Every live wake alarm is itself a wake timer, so admission also reads the constant-time window-end heap head and refuses to enter suspend once any alarm's tolerance window has ended without delivery; an alarm inside its window can still be met by programming that end as the low-power wake. Draining and rearming the queue is what makes admission possible again. Once authority and completion capacity are validated there is deliberately no process-teardown drop operation; the alarm survives requester death so it can resume or relaunch the process, while port cancellation still disarms it before the completion is committed.

An early wake or device refusal rolls back the suspended prefix in reverse order. Recovery retries from the last unavailable provider and drains *all* wake callbacks and kicks, including partial arming, before another cycle is admitted. The transaction cursor is noncopyable so two owners cannot disagree about which devices remain suspended. Mac tests cover a concurrent kick before parking and 10,000 software transactions including failures; these are not physical power transitions, drain measurements or endurance results.

`SystemSleep.suspendWithPlatform` is the portable suspend-to-idle/connected-standby platform boundary. After devices are down it parks secondary CPUs, prepares the memory controller for self-refresh, then invokes the boot CPU's deepest-idle primitive. While the machine is idle the platform must hold memory in self-refresh; because the exact hardware transition can be inside that idle primitive, preparation and completion are the portable software boundary. Return finishes the memory-controller transition and resumes secondary CPUs before any device resumes. Secondary-park and memory-preparation refusals are pre-effect and roll back without parking the boot CPU, while a wake racing either refusal still takes the wake path. The boot CPU primitive owns the final atomic armed check paired with the persistent wake kick and evidence that memory reached self-refresh for the idle interval; memory completion and secondary resume after successful preparation are mandatory infallible platform operations.

`SystemShutdown` implements the Off half of the state table through the same validated dependent-before-provider plane. Power-off and restart arm no wake sources, quiesce every device in order, and invoke the platform primitive once only after the plane is down. A device refusal or a definite pre-effect platform refusal resumes the prefix in reverse order with the same cursor recovery rule; once the platform reports the point of no return the transition is terminal and the old kernel instance never resumes devices or admits another shutdown. Both sleep and shutdown transactions consume exactly the validated node prefix even when the caller pins larger order storage.

`power-ports` supplies the architecture half of that platform primitive (PW-225). `ArmSystemPowerPort` maps power-off and restart to PSCI SYSTEM_OFF and SYSTEM_RESET over the admitted SMC client, and `RvSystemPowerPort` maps them to SBI SRST shutdown and cold reboot after probing the extension; because neither interface has a successful return, a returned error or malformed word is a pre-effect refusal. `X64SystemPowerPort` uses validated ACPI evidence instead: hardware-reduced S5 writes the exact sleep-control byte, legacy S5 evidence selection prefers a nonzero usable extended PM1 GAS over the legacy port as the FADT requires; the port validates the three-bit PM1 sleep types and system-I/O or memory-mapped PM1 access in ACPI's byte or word form, ORs the partitioned PM1a/PM1b control reads as ACPI defines and performs ACPI's ordered SLP_TYP+SLP_EN writes to PM1a before PM1b while preserving unrelated implemented PM1-control bits, and restart issues the validated FADT reset-register write. ACPI gives no success feedback, so an issued write is the x64 point of no return even if the old kernel runs briefly; invalid evidence, an unmapped system-memory register or an unwritable port refuses before the first write. PCI-configuration reset or sleep-control routing remains outside the port until the PCI owner supplies it.

`fixedAcpiSystemPower` decodes the FADT evidence that feeds that x64 port (PW-226, PW-255). It validates the table signature, length, checksum and reserved byte; applies RESET_REG_SUP before exposing reset evidence; enforces ACPI's eight-bit, zero-offset space rules for RESET_REG, SLEEP_CONTROL_REG and SLEEP_STATUS_REG, including in-range PCI device/function numbers; treats the hardware-reduced sleep control and status registers as one pair that must be present together or not at all, because the control write is meaningless without the WAK_STS readback and exactly one described register is inconsistent firmware rather than half an interface; and, on non-hardware-reduced machines, requires the nonzero legacy PM1a control port with PM1_CNT_LEN at least two while preserving legacy and extended block addresses exactly; a partially zero or misaligned PM1 control address, an access size outside byte/word or an extended PM1 address outside that grouping's system-memory/system-I/O spaces is malformed. Hardware-reduced machines must carry a revision-five-or-later FADT and ignore the legacy fixed-register fields as ACPI directs. The decoder does not choose whether an extended address is usable, invoke `_PTS`/`_TTS`, map memory, route PCI configuration space or write a terminal register: machine composition makes those ownership decisions before constructing `X64SystemPowerPort`.

`fixedAcpiPowerEvents` separately preserves the FADT's fixed-event half
(PW-249): positive fixed power/sleep-button and RTC-status meanings after
ACPI's inverted flag senses, RTC-S4, PCI-Express wake and S4-RTC-valid
evidence, and exact legacy/extended PM1a/PM1b event blocks with equal
status/enable halves. The x64 port's bit arithmetic clears only implemented
sticky status bits on write-one, leaves ignored bit eleven alone, masks
unsupported enable bits to zero, treats PCIEXP_WAKE_DIS as a disable rather
than an enable or status source, and exposes only the timer/global/
fixed-button SCI conjunction; it does not infer RTC runtime SCI or decide
button or wake policy. The one piece of the wake arming that is arithmetic
rather than policy, `x64ACPIPM1SleepWakeEnableRequest` (PW-253), maps the
composition's armed wake sources to the exact enable request: bit fourteen
is PCIEXP_WAKE_DIS, so an unarmed PCI Express wake writes the disable bit
set rather than leaving propagation unmasked, and the support mask still
strips every unsupported bit before the write. `X64ACPIPM1EventBlocks` carries the validated PM1a
and optional PM1b base accesses with that equal-half layout (PW-250). The
composition helper applies the FADT's usable-extended-before-legacy selection
to each block and refuses a described but unusable PM1b rather than dropping
half of the partitioned logical register. The port's register-group arithmetic
reads the architectural low 16 status or enable bits at byte offset zero or at
the half-length enable offset, ORs the partitions, treats an unreadable
described partition as no answer rather than zero, writes only implemented
sticky status bits as write-one clear requests and writes the support-masked
enable value to every partition. Physical byte or word access, wider event
halves, serialization and wake policy remain the machine's.

The same decoder preserves the FADT's fixed general-purpose event half
(PW-251): the optional legacy/extended GPE0 and GPE1 block bases with their
byte lengths and GPE1's base number in the `\_GPE` event space that
`_PRW` bit numbers and `_SWS` indexes are written against. A nonzero length
is even (equal status/enable halves) and must carry an address form; either
address form without a length is a partially described block, GPE1_BASE is
zero exactly when no GPE1 block exists, and hardware-reduced machines ignore
the blocks as they ignore the PM1 event blocks. GPE registers are byte wide,
so the extended-address validation keeps the system-memory/system-I/O
byte/word grouping without PM1's alignment contract. `X64ACPICPEBlocks`
composes the validated byte-granular base accesses in the x64 port (PW-252):
`location(gpe:)` maps an event number to its exact block, byte index and bit
with GPE0 numbering from zero and GPE1 from the stated base, overlapping
ranges refused because one bit number would mean two events; byte accesses
index within their status or enable half and answer nil outside it, sticky
status clears write-one (`x64ACPICPEStatusByteAfterWrite`), enables are
plain read/write bits, `x64ACPICPEPendingMask` is the exact
status-and-enable conjunction, and `x64ClearAllACPICPEStatus` is the
pre-sleep write of all ones to every status byte so no stale event wakes the
machine the instant its enable is programmed. `x64ProgramACPICPEEvent` arms
or disarms one event as a read-modify-write of its enable byte, so sibling
events keep their arming and an unreadable byte writes nothing, and
`x64ACPICPEEventSignaled` is the per-event pending conjunction for wake-cause
readback and runtime dispatch. Which events are wake sources
or runtime notifications is power policy and remains the machine's, as do
the namespace GPE block devices. Above those per-event primitives,
`x64ProgramACPICPEWakeArming` programs the enable halves of both fixed
blocks as one exact total write per byte (PW-254): sleep entry's arming is
a complete policy in which every event is either armed or masked, so
`x64ACPICPEWakeArmingByte` consults composition's `armed` answer once per
event number and no read-modify-write or sibling preservation is needed.
`x64ScanACPICPEPendingEvents` is the matching readback, enumerating in
ascending `\_GPE` number order exactly the events whose status-and-enable
conjunction is set — the wake-cause scan after resume and the runtime
dispatch lookup alike — and counting bytes whose status or enable half
could not be read as scan gaps rather than treating unread hardware as
zero or all-ones evidence. `x64ACPIPM1WakeCauseDecode` decodes the logical
PM1 status word after a wake into exact bit-level booleans: WAK_STS, the
RTC and fixed-button status bits and the uninverted PCI Express wake
status bit, never the timer, bus-master, global or ignored bits, which are
not sleep-wake causes. `x64PrepareACPISleepWakes` composes one sleep
entry's fixed-register preparation in ACPI's order over both register
groups: every GPE status byte of both blocks is write-one-cleared before
the first GPE enable lands, so no stale event wakes the machine the
instant it is armed; then every implemented PM1 sticky bit is cleared —
not only the armed ones, because a masked but latched bit is stale
evidence for the next readback — and the arming's inverted enable request
is written support-masked to both PM1 partitions. A level-sensitive input
reasserting its bit after the clear is machine state whose conjunction
with the fresh enables is exactly the armed wake. The sleeping-state
selection, `_PTS`/`_TTS` invocation and the sleep-type write itself remain
the machine's. Hardware-reduced machines have no PM1 event registers at
all, so the port carries their whole fixed wake-cause vocabulary in the
sleep-status register's exact layout (PW-255): WAK_STS is bit seven of the
byte, sticky write-one-to-clear with every other bit reserved, and which
event caused the wake is read back through the interrupt controller's own
evidence rather than fixed event bits. The resume side mirrors the
preparation as `x64ReadACPIWakeCauses` (PW-256): the logical PM1 status
word is read through both partitions with the same
unreadable-partition-is-no-evidence rule as the runtime reads and decoded
into the exact bit-level cause, then the fixed GPE blocks are scanned for
armed-and-pending events in ascending order. The readback clears nothing —
which sticky bits are cleared and when belongs to the dispatch path that
consumes them, because a bit cleared before its cause is consumed is a
lost wake — and disarming the wake set afterwards is the same total
arming primitive with an all-false policy rather than a separate
mechanism. Between preparation and readback stands the entry write
itself (PW-257). The legacy half is exactly the power-off primitive's
ordered PM1a-before-PM1b sequence, because ACPI's SLP_TYP+SLP_EN write
is one mechanism serving S1 through S5: the sleeping-state use reuses
the validated evidence under the `X64ACPILegacySleepEntry` name rather
than duplicating one exact validation, and
`x64WriteACPILegacySleepEntry` names the contract where composition
uses it. The hardware-reduced half is new evidence and arithmetic:
`X64ACPIHardwareReducedSleepEntry` pairs the control write with the
status register because a sleeping state entered without its WAK_STS
readback is a transition whose outcome can never be known, the sleep
type is validated at construction rather than at the point of no
return, and `x64WriteACPIHardwareReducedSleepEntry` issues the exact
one-byte control value. Either write's issued answer is evidence of
the request alone — a platform can refuse the state or wake instantly
on a pending armed event — so `X64ACPISleepOutcome` classifies one
resumed execution from the same status readback the wake-cause decode
consumes: a set WAK_STS is positive evidence of the whole sleep-wake
cycle, a clear one is the conservative not-slept reading under which
platform refusal and unimplemented firmware bits are indistinguishable,
and an unreadable register is no evidence either way. Which sleeping
state a suspend enters, `_PTS`/`_TTS`/`_WAK` invocation and the resume
path itself remain the machine's.

ACPI power-device scans share exact `_HID`/`_CID` candidacy evidence
(PW-278): a device with a more specific hardware ID still matches when its
`_CID` is the target textual ID or a package containing it, compressed EISA
integers decode to the same textual IDs, and referenced or forward-referenced
strings in a compatible-ID package are read through AML's ordinary
data-reference rules. This decides only which namespace devices
a scan examines; every decoder's own object inventory and malformed-firmware
validation is unchanged.

`acpiTimeAlarmDevices` decodes ACPI000E Time and Alarm devices as the
firmware-backed timed-wake surface behind those wake alarms (PW-277). The
scan validates `_GCP` as exact capability evidence — reserved bits clear, DC
wake implying AC wake, the S4/S5 capability chains and the requirement that
S4/S5 wake support carry correct S4/S5 wake-status evidence — and validates
the complete conditional method inventory before one caller-pinned row is
published. Runtime readers and invokers keep ACPI's exact vocabulary rather
than inventing policy: `_GRT` decodes the fixed sixteen-byte real-time
structure including range, reserved-padding, signed-or-unspecified timezone
and Valid evidence; `_SRT` validates and marshals the same ranges before
firmware runs; `_GWS` preserves expired and caused-wake independently and
rejects reserved bits; `_CWS`, `_STP` and `_STV` preserve the exact
zero/one result words; `_TIP` and `_TIV` preserve policy and remaining
seconds including the all-ones never-wake/disabled markers; Notify 0x2 is
the wake-alarm event. Which timer power policy programs, whether the machine
is on AC or DC, how expired events are cleared before sleep, and how generic
`_PRW`/`_DSW`/`_PSW`/GPIO wake routing reaches the interrupt controller remain
machine composition.

The working-state half of the same fixed-event vocabulary is the runtime
dispatch of one SCI assertion (PW-259). `X64ACPIPM1FixedEvent` names
exactly the runtime fixed events — the power-management timer carry, the
global event and the fixed power and sleep buttons — because the RTC bit
is wake-event control, the bus-master bit has no enable half, PCI Express
bit fourteen is wake-only and WAK_STS is sleep evidence rather than a
runtime event. `x64DispatchACPIPM1FixedEvents` reads the logical status
and enable words once each under the same unreadable-partition-is-no-
evidence rule, consumes every enabled-and-pending event in ascending bit
order, and writes each event's exact one-bit write-one-clear to both
partitions only after its own consumption — a bit cleared before its
event is consumed is a lost event, and the clear is immediate per event
rather than batched because a level-sensitive input reasserting during a
later event's consumption is new evidence that must survive. One pass per
assertion is the exact dispatch unit: the SCI is level-triggered, so any
conjunction still or newly set raises the next assertion, and the pass
neither loops on a stuck input nor clears an event it has not consumed.
Runtime arming is the per-event read-modify-write
`x64ProgramACPIPM1FixedEvent`: the logical enable word is read through
both partitions under the same no-evidence rule, exactly the event's own
bit is revised and the word is written back to every partition, so the
timer, global and button enables the machine already runs with are
preserved exactly, and a partition that does not answer writes nothing
because composition must not guess at the sibling bits it would
overwrite. `x64DispatchACPICPEEvents` is the fixed GPE half in ascending `\_GPE`
number order, with the clear ordered by each event's trigger —
composition's exact namespace knowledge of the `_Lxx`/`_Exx` naming: an
edge-triggered event is cleared before consumption because a second edge
arriving while the handler runs cannot latch in a bit that was already
set, while a level-triggered event is consumed first because the handler
is exactly what deasserts the condition and an early clear reasserts at
once. The per-event clear writes exactly the event's own bit, so sibling
events of the same byte keep their latched evidence, and a byte whose
status or enable half cannot be read is a counted gap whose events are
neither consumed nor cleared. What an event means — the AML method
invocation, the device wake — remains composition's consumption.

`acpiGPEEventMethods` is that namespace half of GPE consumption (PW-265).
It scans methods directly under the root `\_GPE` scope as the system-wide
fixed event number space and methods directly under every device whose
`_HID` is ACPI0006 as that block device's separate block-relative number
space. `_Lxx` means level-triggered and `_Exx` edge-triggered, with `xx`
exactly two uppercase hexadecimal digits, so the namespace vocabulary is
zero through 255 in each space. A method must take no arguments; duplicate
or dual-trigger evidence for one number in one space is conflicting, and
validation completes before any caller-pinned row is published. The rows
preserve the method node, number space, event number and trigger;
`acpiInvokeGPEEvent` later invokes exactly that zero-argument method and
refuses a returned value because ACPI gives event methods no return value.
Equal numbers in the fixed space and a GPE block never alias. The scan is
boot or transition composition because namespace evaluation may allocate;
interrupt or deferred dispatch uses the copied rows to supply the port's
edge/level answer and the consumption method.

`acpiGPEWakeMethods` is the matching wake-source half (PW-266). `_SWS` in
the root `\_GPE` scope names a system-wide fixed GPE index, while `_SWS` in
an ACPI0006 device names an index relative to that block device; the scan
keeps those spaces separate and binds each zero-argument `_Wxx` method to
its exact index. `acpiGPEWakeMethodForSystemWakeSource` resolves the `_SWS` domain and
integer without reinterpreting them: a fixed index uses the root space, a
block-relative index requires the exact ACPI0006 scope, a PM1-status answer
has no `_Wxx` row and an unknown or above-255 index cannot name the
two-digit vocabulary. `acpiInvokeGPEWakeMethod` invokes the method after
the system-wake readback so shared-GPE firmware can issue the device wake
Notify, and a returned value is refused because the interface consumes no
result. The method is optional: absent evidence means the index's single
`_PRW` user or other composition evidence must identify the device.

Package-form `_PRW` evidence is not one undifferentiated device/bit pair
(PW-267). ACPI gives the package's device reference three distinct meanings:
an ACPI0006 GPE block device with a block-relative bit, a GPIO controller
whose `_AEI` object has a zero-based event index, or an ACPI0013 Generic
Event Device whose `_CRS` has a zero-based interrupt-descriptor index. The
wake decoder validates the exact device evidence and preserves those cases
separately. GPIO evidence is accepted only after the `_AEI` resource template
validates as GPIO Interrupt Connection descriptors for that controller,
its mandatory one-argument `_EVT` exists, and the `_PRW` index is in range; an ordinary device reference or out-of-range
event index is malformed rather than silently treated as a GPE block.

`acpiGenericEventDevices` decodes every ACPI0013 Generic Event Device
(PW-268). Its `_CRS` must be a resource template of one-interrupt extended
Interrupt descriptors, because `_PRW` indexes descriptors and `_EVT` receives
the descriptor's GSIV number. The rows preserve the exact descriptor index,
interrupt number, trigger, polarity, sharing and wake capability. Reserved
flag bits, producer or resource-source-relative interrupts, duplicate GSIVs,
non-interrupt descriptors and multi-interrupt descriptors are refused rather
than reinterpreted as global event numbers. Duplicate validation orders only
transient copies of the 32-bit numbers in radix passes, so a descriptor-rich
device costs its own descriptors rather than scanning every earlier one. For
event numbers zero through 254 a `_Lxx` or `_Exx` method under the GED takes
precedence over `_EVT` only when its trigger matches the interrupt descriptor;
dual-trigger or wrong-trigger evidence is conflicting or malformed. `_EVT` remains mandatory
and receives the GSIV, while a matching numbered method takes no arguments.
`acpiGenericEvent` resolves package-form `_PRW` evidence by device and
descriptor index, `acpiGenericEventForInterrupt` resolves a dispatching
interrupt by device and GSIV, and `acpiInvokeGenericEvent` performs the exact
serialized invocation while refusing a return value. Interrupt-controller
claiming, masking and acknowledgement, device-level clearing, deferred
execution and Notify routing remain machine composition.

`acpiGPIOEventDevices` decodes GPIO-signaled ACPI events (PW-269). A GPIO
controller is admitted through the `_AEI` object in its own scope; that object
must evaluate to a resource-template Buffer containing only GPIO Interrupt
Connection descriptors whose resource source resolves back to the controller.
Every descriptor preserves the zero-based `_AEI` index package-form `_PRW`
uses, its exact trigger, polarity, sharing, wake capability, pin-configuration
byte and debounce field, and a slice of the flat pin output. Pin number
`0xffff` is ACPI's no-pin marker and is ignored; every usable pin becomes a
fixed row carrying its controller-relative number and descriptor index. A
package-form wake reference to a descriptor containing no usable pin is
malformed because it names no event. The mandatory one-argument `_EVT`
receives that pin number, while for pins zero
through 254 a correctly triggered `_Lxx` or `_Exx` method takes precedence and
takes no arguments. Wrong-trigger, malformed, duplicate or dual-trigger
method evidence fails closed, as do producer-relative resources, nonzero
reserved fields, resource sources naming another device and pins claimed
twice. As in the Generic Event Device decoder, duplicate validation orders
transient copies of the 16-bit pin numbers in radix passes rather than making
a pin-rich controller scan its earlier pins. `acpiGPIOEventDescriptor`
resolves package wake evidence by controller and descriptor index,
`acpiGPIOEventPin` resolves interrupt dispatch by controller and pin, and
`acpiInvokeGPIOEvent` performs the exact serialized invocation while refusing
a return value. GPIO-controller claiming, pin configuration, masking,
acknowledgement, deferred execution and Notify routing remain machine composition.

`AcpiGPEEventMethodLookup`, `AcpiGPEWakeMethodLookup`,
`AcpiGenericEventInterruptLookup`, `AcpiGPIOEventPinLookup` and
`AcpiGPIOEventDescriptorLookup` are the dispatch-side indexes over those
copied rows (PW-271 and PW-272). Construction validates
every complete key, radix-orders row indices into caller-pinned order storage
without reordering the firmware evidence, and rejects duplicate keys before
publication. Runtime lookup binary-searches the immutable order instead of
scanning unrelated rows or depending on hash collisions. The linear scan
helpers remain small-composition convenience interfaces; a large interrupt
or deferred-dispatch path uses the exact index for its fixed/block GPE space,
device/GSIV key, controller/pin key or controller/descriptor-index key. The
wake-method index applies the same `_SWS` domain and exact-block-node rules as
the scan resolver.

`AcpiRuntimeEventQueue` is the fixed-capacity deferred half of the ACPI
runtime-event model (PW-273). Interrupt-side intake resolves a fixed or
block-relative GPE number, a GPIO controller/pin assertion or a Generic Event
Device interrupt through the exact dispatch index and appends the validated
method row in arrival order. GPIO intake uses the descriptor index rather than
scanning unrelated `_AEI` rows for the trigger. The row preserves the trigger
evidence machine composition needs for ACPI's ordering: an edge source is
cleared before queueing and may be enabled again, while a level source stays
disabled until method completion and is cleared before re-enabling. A full
queue refuses the intake explicitly, leaving the event pending or masked in
machine state rather than dropping or overwriting it. `acpiDrainRuntimeEvent`
removes the oldest row, invokes its exact `_Lxx`/`_Exx` or `_EVT` interface
and returns precise completion-or-failure evidence for that trigger-dependent
completion.

`AcpiEventLookupTests` covers exact generations, non-adjacent duplicate keys,
malformed rows, capacity failure, fixed/block separation, index construction
and lookup cost on 256 and 4,096 rows. `AcpiRuntimeEventTests` covers exact
fixed-GPE, GPIO and Generic Event Device intake, ring order, capacity refusal,
method-vocabulary boundaries, descriptor consistency and exact invocation
failure evidence.

The hardware-reduced machine's sleep cycle is the same contract in one
register pair (PW-260). `x64PrepareACPIHardwareReducedSleep` is the pair's
whole preparation — the constant bit-seven clear of the sleep-status
register before the entry write, because there are no PM1 event registers
or fixed event enables and wake arming is the interrupt controller's own
evidence — and it is not optional arithmetic: WAK_STS is sticky, so a bit
left set from a previous wake would make a refused or never-entered
transition classify as `slept`, indistinguishable in the readback from a
real cycle. `x64ReadACPIHardwareReducedWake` is the resume half: the
status byte read and outcome classification, clearing nothing because the
sticky bit belongs to the dispatch path consuming it and treating a
missing answer as no evidence rather than a zero byte.

`X64ACPILegacySleepPort` is the embedded x64 access boundary of the
legacy fixed-register cycle (PW-263). It joins the separately validated
PM1 control entry, fixed PM1 event blocks and optional fixed GPE blocks,
refusing a composition that names one block as both control and event
evidence. Every system-memory access is revalidated in the machine's
actual paging mode immediately before use. Preparation preflights the
complete fixed write surface before its first byte, then performs the
pure primitive's ordered GPE-clear, GPE-arming, PM1-clear and PM1-arming
writes; entry preflights both control partitions and the complete wake
readback surface before the point-of-no-return write. Firmware's byte
form reads and writes a complete PM1 event register as ascending low and
high bytes, while PM1 control keeps the narrower existing contract of
touching only the second byte because SLP_TYP and SLP_EN live there and
the low byte must not be rewritten artificially. GPE registers are byte
wide and use exact byte accesses. The port exposes the PM1 outcome and
complete fixed wake-cause scan without clearing them, and clears consumed
sticky bits only through explicit per-bit calls after consumption.

`X64ACPIHardwareReducedSleepPort` is the embedded x64 access boundary of
that pair (PW-262). It revalidates system-memory registers against the
machine's actual paging mode immediately before access through
`x64ACPIHardwareReducedSleepAccessValid`, preflights both the control and
status halves before the entry write because a state entered without its
readback half would have unknowable outcome evidence, performs the exact
preparation/control/clear bytes, and exposes the readback outcome without
clearing it. Interrupt-controller wake arming, `_TTS`/`_PTS`/`_WAK`, device
quiescing and state selection remain system composition.

One SCI assertion is one dispatch unit across both fixed halves (PW-261):
`x64DispatchACPIEvents` runs the fixed PM1 pass and the fixed GPE pass of
the same interrupt in a single composed pass, fixed half first because it
is the bounded constant-time vocabulary while the GPE half scales with
machine capacity, each half keeping its own consumption-before-clearing,
edge/level and gap-accounting rules, and both results reported separately
under `X64ACPIDispatch` because their evidence vocabularies differ. The
composed pass never loops on a stuck input: whatever conjunction remains
or newly latches in either half raises the next level-triggered
assertion, and a machine without fixed GPE blocks dispatches the fixed
half alone.

`X64ACPIFixedEventPort` is the embedded x64 access boundary of that runtime
dispatch (PW-264). It and the legacy sleeping-state port use one shared
fixed-register access mechanism for PM1 event and GPE bytes, while the
sleeping-state port keeps PM1 control's narrower high-byte contract. Runtime
arming is per event rather than sleep entry's
total arming: a fixed PM1 operation preflights the described enable
registers, reads the logical enable word, revises exactly the event's bit
and writes both partitions, while a fixed-GPE operation performs the same
read-modify-write in the event's one enable byte. Dispatch performs every
system-memory or port access through the same immediate paging-mode and
width validation but deliberately does not preflight the whole surface:
runtime dispatch is evidence consumption rather than a point-of-no-return
write, so unreadable PM1 evidence is reported as absent evidence and
unreadable GPE bytes as exact scan gaps. One call is one SCI assertion,
fixed PM1 events before the ascending fixed-GPE scan, with edge-triggered
clears before consumption and level-triggered clears after it. Interrupt
controller masking and acknowledgement, AML method invocation and event
meaning remain composition.

`fixedAcpiPCCSubspaces` decodes the Platform Communications Channel Table that a performance register in ACPI's platform-communications-channel space indexes (PW-235, PW-236). It validates the table signature, length, checksum, reserved bytes and global reserved flag bits before any entry is read, validates all six subspace types completely before the first row is published into caller-pinned storage, and preserves every immutable fact exactly: shared-memory base and length, doorbell register with its preserve/write masks, nominal latency, maximum periodic access rate in commands per minute, minimum turnaround, the type 1-4 platform interrupt and its polarity/mode flags, and the acknowledgement, command-complete, command-update and error-status registers of the extended and hardware-register forms, including the type 5 layout whose completion and error registers precede its timing fields. Validation follows each type's exact contract: type 0-2 memory must continue beyond its eight-byte header, type 3/4 memory must be at least its sixteen-byte header, type 5 memory may be absent (with its base ignored) or must at least hold its signature, types 1-4 may use functional fixed hardware while types 0 and 5 may not, type 1 does not support level-triggered interrupts, extended acknowledgement is mandatory exactly when a live level-triggered interrupt needs it, extended completion masks must name evidence, type 5 must be version one, and a responder's doorbell alone may be an all-zero GAS. At most 256 rows are valid. Entries longer than their type's canonical form keep their exact stated length, and the validated row count bounds the subspace index a PCC-space register may name.

`PCCChannel` supplies the fixed-storage transaction arithmetic and ownership machine above that evidence (PW-236, PW-237). PCCT validation now carries the exact subspace contract: global reserved flags and the 256-subspace bound, type-specific shared-memory minimums, type 5 version and memoryless form, functional-fixed-hardware register spaces where types 1 to 4 permit them, edge/level acknowledgement requirements, and the responder's optional all-zero doorbell. Shared-memory geometry names PCC address zero exactly (after the 8-, 16- or 4-byte header by type), and PCC-space register descriptors use the descriptor access-size byte as the subspace ID while their bit width/offset define a little-endian field whose edge bits are preserved under channel ownership. Type 0-2 command words and interlocked status access, extended flags/length/command headers, CPPC read/write command values and type 5 inverse completion/error polarity are exact fixed arithmetic or narrow access operations. `PCCCPPCClient` carries the CPPC ordering above a serialized type 0-2 channel (PW-238): several same-subspace register writes are staged while the operating system owns memory and committed by one write-registers command, a read-registers command may not overtake staged or in-flight writes, type 0's implementation-defined initial completion bit is distinguished from later ownership evidence, doorbell retry, exact completion consumption, platform-error polarity, turnaround and periodic-rate pacing remain explicit, and no payload read or write is permitted while the platform owns the memory or the subspace signature is absent. The client does not sleep or pretend that nominal latency is a timeout; completion belongs to the composition's timer or platform-interrupt path.

The serialized channel orders payload/header publication, memory ordering, ownership transfer and the doorbell exactly. A doorbell access refused after ownership transfer is an explicit retryable awaiting-doorbell state rather than a lost or duplicated command. Completion polling consumes completion once, orders it before response reads, reports masked platform errors and treats nominal latency only as overdue evidence because it is not a safe cancellation boundary. Minimum turnaround is measured from completion; maximum periodic access rate is a fixed one-minute budget in commands per minute and applies only to periodic evaluation, not infrequent event-driven commands. Type 4 responder ownership is inverse: the operating system first arms readiness through the update register without a doorbell, clear completion evidence means a notification is waiting, and it completes processing through the update register and rings a present doorbell only when the notification requested it. Machine composition still owns register mapping and system-I/O or functional-fixed-hardware access, serialization, sleeping and interrupt routing/acknowledgement.

`power-ports/tests/Aarch64SystemPowerProbe/run.sh` executes `ArmSystemPowerPort` on bare-metal aarch64 QEMU in two machines, one ending in power-off and one in restart (PW-227). The probe's EL3 PSCI stand-in answers the version probe, counts terminal requests and validates the exact function number and zero operands. Before acceptance it answers first with a defined refusal and then with a malformed terminal return, both of which the port must report as pre-effect false; in the accepting mode the firmware boundary reports SYSTEM_OFF or the original architectural SYSTEM_RESET after validating it, because an accepted terminal PSCI operation cannot return to the probe. `power-ports/tests/Rv64SystemPowerProbe/run.sh` does the same for `RvSystemPowerPort` on rv64 QEMU (PW-228): its machine-mode SBI stand-in answers the SRST extension probe, records exact type/reason operands, exercises refusal and malformed returns, and reports acceptance of shutdown or cold reboot at the firmware boundary. `power-ports/tests/X64SystemPowerProbe/run.sh` executes `X64SystemPowerPort` on QEMU's q35 ACPI machine in power-off and restart modes (PW-229): absent mechanisms and malformed PM1/reset evidence refuse before effect, then the production port issues q35's exact legacy S5 write at port `0x604` or FADT reset write at port `0xcf9`; QEMU power-off or `-no-reboot` termination is the machine evidence, while the true return is only the documented point-of-no-return write. Before that terminal write the x64 probe also executes the port's memory-mapped legacy, hardware-reduced power-off and reset forms in passive harness memory (PW-230), proving exact bytes, bit preservation and no-store mapping refusal without treating ordinary RAM as terminal machine evidence. That passive memory pass also proves that a five-level-only canonical mapping refuses on the four-level machine before PM1a's first legacy store or the reset byte store (PW-232). The same boundary executes `X64ACPILegacySleepPort` in passive memory (PW-263): preparation emits the exact fixed GPE and PM1 clear/arming bytes, entry preserves unrelated control bits in word form and touches only the high control byte in byte form, the readback scans exact wake causes, post-consumption WAK_STS clearing reaches both partitions, an overlapping control/event composition is refused, and a five-level-only GPE mapping prevents both preparation and entry before their first store. It executes `X64ACPIFixedEventPort` in passive memory as well (PW-264): runtime PM1 and GPE programming preserves sibling enables, dispatch orders fixed events before ascending GPE events, edge and level clears are observed on opposite sides of consumption, byte-access PM1 registers receive both bytes, invalid mappings produce programming refusal, absent fixed evidence and exact GPE scan gaps without stores. It also executes `X64ACPIHardwareReducedSleepPort` against passive memory and the scratch registers of two 16550 serial ports (PW-262): preparation and post-consumption clearing write exactly the hardware-reduced WAK_STS byte in both access spaces, entry writes the exact control byte only after preflighting both register halves, the readback distinguishes slept, not-slept and absent evidence, and a five-level-only status mapping refuses before the control store. The serial scratch registers are plain byte stores used as observable system-I/O access evidence, not evidence of ACPI sleeping-state hardware. Separate power-off images finish through ACPI's word and byte system-I/O access forms (PW-231), so the byte path is machine-tested rather than inferred from the word path. These runs are machine-boundary evidence for the SMC/ECALL/ACPI contracts, not evidence of physical power removal or board reset latency.

`deviceTreeSystemPowerMethods` supplies the devicetree register primitive that platform shutdown closure needs on syscon boards. It validates `syscon-poweroff` and `syscon-reboot` nodes in two immutable passes, resolves each legacy `regmap` phandle to an enabled node whose compatible strings include `syscon` and also accepts the modern child-of-syscon structural form, preserves exact method/provider node identity, and rejects unknown or disabled register maps, duplicate evidence, unaligned offsets, zero masks and values outside their mask before any method row is published. Either an explicit byte `offset` or the address of one exact-width `reg` tuple supplies the register offset, with `offset` winning when both appear. The legacy mask-only form uses the mask as the value of a whole-register write; an absent mask is also a whole-register write. `SystemPowerRegisterWrite.write(at:read:write:)` performs that validated little-endian masked write through composition-owned aperture accessors: the decoder never maps registers, synchronizes access or decides whether the write returns, and machine composition must still connect the method to `SystemShutdown`'s exact pre-effect/point-of-no-return contract.

`deviceTreeGPIOPowerOffMethods` supplies the other reset-binding primitive. It validates a singular `gpios` tuple against an enabled controller carrying empty `gpio-controller` and one-cell `#gpio-cells`, requires at least the two-cell form needed for the standard final polarity/flag cell, preserves the exact immutable specifier bytes, distinguishes explicit active/inactive/timeout delays from omission, and applies the binding's 100 ms/100 ms/3,000 ms defaults only through the row's resolved timing. The empty `input` property remains exact firmware evidence: composition initially leaves the line as an input until power-off rather than driving inactive at boot. `SystemPowerGPIOPulse` turns the resolved timing into the binding's exact drive-active, drive-inactive, drive-active, timeout step sequence with saturating Boot-time deadlines; GPIO controller ownership, physical polarity, line actuation, timer execution and the same shutdown point-of-no-return decision remain machine composition.

WakeLock creation receives the resolved process, kind, scope, entitlement decision, an already copied fixed-size audit reason and absolute Boot-time deadline. The process is audit attribution, not close authority: WakeLock handles are ordinary transferable capability handles, and the kernel object layer owns duplicate/transferred references in every process. It calls `release` exactly once when the last handle closes; this table never destroys an object merely because the acquiring process exited. The table itself occupies caller-pinned fixed slots; acquire, lookup, final release, expiry and revocation never allocate and handles carry a slot generation so recycling cannot validate a stale handle. Finite deadlines also occupy one intrusive fixed-storage heap, so `nextExpiry` and expiry are proportional to due locks rather than empty table capacity, while a counted system scope lets system-suspend admission answer without scanning. Active assertions form an intrusive list, so the complete who-holds-what snapshot never walks expired or revoked objects merely retained by handles. Device/subsystem scopes occupy another intrusive chain in caller-pinned power-of-two hash buckets, so DeviceKit's exact slot-power query does not scan unrelated locks or empty capacity. A CPU lock without a finite deadline is refused; the power service resolves LibTessera's zero timeout to its default before creation. Expiry and power-policy revocation end the power assertion before delivering attribution, but not the WakeLock object: it remains queryable as `.expired` or `.revoked` so the object layer can assert PEER_CLOSED and serve Object.info until the last handle closes, at which point `release` recycles the slot. The returned holder gives the service the audit and notification attribution; `SystemSleep.admit`'s `expired` callback preserves those notices when admission performs the atomic expiry check. Scope is exact: a device/subsystem lock blocks that slot's low-power transition without by itself refusing system admission; a system-scoped lock blocks system sleep and every dependent slot. DeviceKit's slot suspend path therefore evaluates the device scope while `SystemSleep` evaluates only the system scope.

`ThermalZones` is the serialized fixed-slot registry for zones discovered in firmware tables and zones supplied by sensor drivers. Each registration carries its authenticated owner, origin, platform/skin role, strictly ordered thresholds and Boot-time freshness window; only the owner can refresh or remove it, generationed handles reject stale hot-plug IDs, and out-of-order samples are refused. Evaluation follows the live-zone list rather than empty capacity. Skin zones participate on handheld hardware, including when docked, and are ignored elsewhere. Missing, future, stale or incomplete input fails closed to Critical rather than dropping a thermal constraint.

For a zone described by firmware, build its `ThermalTrip` table (devicetree millidegrees, or ACPI tenths of a kelvin through `ThermalTrip(kind:deciKelvin:)`) and call `ThermalZones.registerFirmwareZone`, or `thermalThresholds(fromFirmwareTrips:margins:)` for the thresholds alone. Critical is the lowest `critical` trip (else the lowest `hot`, else the highest trip), Serious the lowest `hot` trip below it, Fair the lowest `passive` trip below that; a missing trip is placed a board-supplied `ThermalTripMargins` step below the next threshold, and fan (`active`) trips never lower a throttling threshold. `thermalFreshnessWindow(pollingMilliseconds:missedPolls:)` turns the firmware polling period into the zone's freshness window, `thermalPollingPeriod` turns it into Boot-time nanoseconds, and `ThermalPoll.registerFirmwareZone` installs zone and poll entries as one boot registration (rolling the zone back when the fixed poll table is full). A zero ACPI `_TZP` period is firmware's event-driven answer: `AcpiThermalEventTable` binds exact thermal-zone namespace nodes to generationed kernel zones, routes Notify 0x80 to a fresh `_TMP` sample, routes Notify 0x81 to a complete re-read and replacement of the trip-derived thresholds while preserving the sample, and reports Notify 0x82 for cooling-device association re-reading. If replacement evidence cannot be evaluated or represented, the router invalidates the old sample so the next evaluation fails closed instead of treating obsolete input as fresh. `ClusterGovernor.throttlePercent` is the share of nominal frequency the cap withholds, for `PowerSample.cpuThrottle`.

`ThermalPoll` is the fixed backing that turns those firmware polling periods into Boot-time deadlines. A boot composition normally registers each firmware zone with its first read due immediately, then services bounded due batches through the board's sensor-read callback; missed periods coalesce to the next future boundary, a failed read leaves the previous sample to go stale, and a zone that no longer accepts records loses its poll entry. The due heap makes `nextDue` constant work and exact zone/owner hash chains keep removal and firmware-owner teardown off unrelated capacity.

`deviceTreeThermalCooling` reads the separate devicetree cooling topology. Nodes carrying `#cooling-cells` become sorted provider rows (only the binding's two- and three-cell forms), valid trip children retain their exact temperature, hysteresis and type, and each cooling map binds a same-zone trip to exact cooling-device tuples. A three-cell tuple preserves its thermal-mitigation-device index; minimum/maximum state cells and the all-ones no-limit marker remain exact rather than being rewritten into policy. Forward provider references resolve, references to unknown or disabled providers are malformed, ordered concrete state ranges must not invert, contribution ratios are preserved unnormalised, and fixed map/reference output is validated before publication. The decoder does not actuate fans or processors: cooling ownership and contribution policy remain machine composition.

ClusterGovernor programs a board-supplied frequency ceiling before admitting dispatches, either from caller-pinned zone snapshots or directly from a `ThermalZoneEvaluation`. Share one serialized governor per cluster. Its fixed-window CPU-ns reservations are pooled across the cluster's CPUs, charged to the class cap even when admitted before a band change, and stop at the window boundary. The worst applicable firmware/sensor zone wins. A failed actuator denies new dispatch slices. The platform must enforce the ceiling on already running CPUs, preempt at the admitted slice boundary, and supply certified OPPs and budget parameters. `thermalThrottlePolicy` exports the same escalation to the scheduler: frequency-only pressure in Fair, Background/Utility restriction in Serious, an added UserInitiated cap in Critical, and never a quota for UserInteractive or Deadline work.

The single-writer PowerPageWriter publishes the existing LibTessera §18.1 64-byte PowerInfo record and the 64-bit refresh sequence at offset 64 of a fresh, pinned 4096-byte page. Give clients read-only mappings only after the first sample. Publication precedes notification; readers retry at most eight times and never accept an interrupted refresh. `publishThermalState` revises only the thermal band, CPU throttle and update time of that published baseline, so the thermal producer cannot erase power-service facts; `PowerPageWriter.publishThermalEvaluation` in `TarwinThermal` applies the zone registry's fail-closed visibility rule before calling it. Native scheduler dispatch, sensor/actuator hardware, read-only mapping grants and physical 10,000-cycle endurance are not demonstrated by the package tests.

### Power system calls (LibTessera §18.2)

`PowerCallBackend` is the kernel side of `WakeLock.acquire` and `Power.scheduleWake`, and `copyPowerInfo(from:into:)` serves a trapping `Power.read` from the power page. Implement `PowerCallHost` once in the kernel composition (the Boot clock, entitlements, front-most and audio-output state, port handles and completion reservations, the user-memory accessor, handle installation, the audit log, object signals and process resume) and construct the backend with the power service's `WakeLockPolicy`. `acquireWakeLock` checks authority and the port before it reads the caller's reason, applies the kind's default and maximum timeout, and posts the completion carrying the handle; any refusal leaves nothing behind. `expireWakeLocks` and `revokeWakeLock` end assertions and tell the object layer, which closes with `WakeLocks.release`. `scheduleWake` registers an alarm that outlives its process; `deliverWakes(limit:)` hands due alarms to the host and `cancelWake` drops one cancelled through its port. The system-call layer's `PowerCallContext` maps onto these one to one. The tests drive the calls against a host model, not a booted kernel.

The `TarwinPowerCalls` product binds that backend to the system-call layer. Pin one `PowerCallState` (the wake-lock table, the wake alarms, the kernel's mapping of the power page, the host, the policy) once the first power sample is published; before that it refuses to build. For each trapping process the entry path makes a `PowerCallBridge(state:process:userRange:)` and hands it to the provider's `PowerCalls`; the host additionally implements `PowerCallUserMemory` for the copy to the caller. `PowerCallState` also carries wake delivery, wake cancellation, lock expiry and revocation for the timer and policy paths. `sh check-calls-profile.sh` builds the bridge as non-allocating Embedded Swift for the three ISAs. Run its tests with `swift test --filter TarwinPowerCallsTests`.

### Power suite cycles (§34.1)

Implement `SuspendPlatform` once for the board: the Boot clock, wake-source arming, device suspend and resume, and the secondary-CPU, memory self-refresh and boot-CPU idle steps. `SystemSleep.suspend(_:on:)` and `recover(on:)` run a cycle over that value. `runSuspendCycles` runs a `SuspendCyclePlan` (mode, cycle count, self-wake interval and tolerance, resume bound, recovery attempts, all supplied by the lab) through the normal admission and suspend path and returns a `SuspendCycleTally`: successful and failed cycles, the first failure and its cycle, and the worst resume latency. A cycle succeeds only when it finished by the wake timer, not early and within the bound, with the Boot clock monotonic, devices balanced and its alarm due. `SuspendCycleTally.writeEvidence` writes the counter record that the acceptance collection reads from the `power.10000-cycles` capture into a caller-provided buffer. The conformance guest holds one such implementation for the aarch64, x64 and rv64 QEMU machines (`conformance/guest/Sources/GuestCases/Power.swift`); `sh conformance/check-power-guest.sh` runs the 10,000 cycles on them (PW-038), the connected-standby case `power.connected-standby` (PW-127), then the wake-source case `power.wake` (PW-039, PW-040) and the thermal-policy case `power.thermal` (PW-041).

### Process energy (§26.5)

`EnergyLedger` uses fixed process, CPU and driver-counter slots. At dispatch,
idle and each **observed** frequency change, settle the old interval and bind
the next accounting context. Use the scheduler's charging context during
direct IPC donation, not the currently executing server. `CPUEnergyModelSet`
validates caller-pinned exact frequency/microwatt operating-point ranges per
CPU (shared immutable ranges may serve identical CPUs) and looks up the actual
CPU/frequency by direct index plus binary search. Boot composition may use the
in-place fixed-storage sort for unordered firmware slices. Frequency zero is
only the idle sentinel: pairing it with a running process (or a nonzero
frequency with idle) is malformed dispatch evidence and is rejected without
mutating accounting. An observed nonzero frequency absent from that certified
model appears as unmodelled CPU-ns rather than being interpolated or using an
estimated ceiling as a measured rate.

Bind each GPU, display or radio work context to its retained process at
creation. Only its authenticated driver channel may report ordered cumulative
microjoules above the observed baseline. Loss records a gap; reset requires
a new binding. Never feed a shared whole-device meter into a per-process
binding. Export the final summary before recycling the process slot. The
power-service view and scheduler/driver hooks must use the same serialized
book and clock. ACPI control-method batteries are firmware evidence, not a
percentage: `acpiBatteryInformation` prefers a valid `_BIX` while validating
any overlapping `_BIF` agreement, requires `_BST`, preserves exact capacity
units, design warning/low values, measurement limits, cycle count, swapping
capability and unterminated identifying strings in fixed output, and refuses
contradictory or incomplete battery objects (PW-177). Smart Battery
subsystems behind an SMBus host controller are separate evidence:
`acpiSmartBatterySubsystems` validates every ACPI0002 device's exact
zero-through-four `_SBS` configuration in namespace order, preserving the
maximum battery count and whether a manager or selector is present without
inferring present batteries, charge state or SMBus topology (PW-243). The
matching ACPI0001/ACPI0005 EC-based SMBus host-controller scan preserves
`_EC` as its exact WORD: high-byte controller offset in embedded-controller
space and low-byte query value for all SMBus events, with SMBus 1.0 against
2.0 distinguished by hardware identifier and no register or slave-device
behavior invented (PW-247). Fixed
`fixedAcpiSmartBatteryLevels` decoding preserves the SBST's exact
machine-specific warning, low and critical milliwatt-hour thresholds for
those systems without ordering, clamping or choosing the power-management
response (PW-244).

`acpiBatteryStatus` is
the separate runtime `_BST` read: exact state bits and DWORD rate, capacity
and voltage, with ACPI's `0xffffffff` unknown marker preserved rather than
converted into a false zero. AC adapters and other ACPI power sources are
likewise exact topology: `acpiPowerSources` validates `_PIF` ratings and
state bits, `_PCL` powered-consumer references and `_PRL` redundancy groups
into fixed rows, strings and reference tables, while `acpiPowerSourceOnline`
is the separate mutable `_PSR` zero/one read (PW-178). Their runtime control
halves are equally exact: battery charge-time and time-at-rate estimates,
measurement averaging/sampling, maintenance calibration and charge control,
peak-power characteristics/state/thresholds, thermal charge throttling and
remaining-capacity trip points validate caller input before invoking
firmware and preserve ACPI's exact status/result DWORDs rather than turning
failure or unknown values into zero (PW-196). Revision-one control-method
battery `_OSC` negotiation is equally exact: the battery UUID is encoded in
ACPI's `ToUUID` byte order, count-two input carries only the query bit in
DWORD0 and the three defined operating-system feature bits in DWORD2, while
the returned standard error bits and disregarded DWORD2 echo are preserved
without inventing feature acknowledgement bits (PW-246). Battery
notifications are live
input rather than polling hints: `AcpiBatteryEventTable` routes Notify 0x80,
0x81, 0x82 and 0x83 through fixed node/battery indexes, atomically replaces
`_BST` and `_BMD` evidence or invalidates it when replacement fails, marks
static information stale until `acpiEvaluateBatteryInformation` produces a
complete replacement row in scratch storage, and preserves power-threshold
crossings as events rather than inventing an object to read (PW-241). Power
sources add `_PCS`
current-output evidence and `_PST` output threshold programming with the
same reserved-shape and exact-status treatment (PW-197). Power-source
notifications are live input as well: `AcpiPowerSourceEventTable` routes Bus
Check, the AC-adapter 0x80 online notification and `_PCS` Notify 0x83
through fixed node/source indexes, atomically replaces `_PSR` and `_PCS`
evidence or invalidates it when replacement fails, and marks `_PIF`
information stale until `acpiEvaluatePowerSourceInformation` produces a
complete replacement in scratch storage without re-reading powered-consumer
or redundancy topology (PW-245). ACPI power meters
are decoded as measured-energy input rather than policy: `acpiPowerMeters`
validates revision-independent `_PMC` capability/unit/accuracy/averaging
and hardware-limit words, identity strings and `_PMD` metered-device
references atomically into caller-pinned output; `_PMM`, `_GAI` and `_GHL`
preserve unavailable markers, while `_PTP`, `_PAI` and `_SHL` validate
ranges and preserve exact status words (PW-198). Power-meter
notifications are likewise live input rather than polling hints:
`AcpiPowerMeterEventTable` routes Notify 0x80 through 0x84 through fixed
node/meter indexes, atomically replaces `_PMM`, `_GHL` and `_GAI` runtime
evidence or invalidates it when replacement fails, marks capabilities stale
until `acpiEvaluatePowerMeterCapabilities` produces a complete `_PMC`
replacement in scratch storage without touching `_PMD` topology, and
preserves hardware-limit enforcement as an event rather than inventing an
object to read (PW-242). Wireless Power Calibration
devices add an atomically validated ACPI0014 scan, exact `_WPC` operational
state, `_WPP` no-poll/tenths-of-second cadence evidence and strict Notify
action-family classification without inventing participant-radio routing
(PW-199). Intrusive inverse CPU
lists and reference counts keep a
per-process sample or close proportional to that process's active accounting
state rather than to the machine's CPU and driver-counter capacity. Battery
usage reporting samples every open account at one Boot-time instant through
the intrusive open-account list; empty capacity and exported history are never
scanned, and rows that cannot settle are reported as accounting gaps rather
than zero energy. The tests exercise the real bootstrap scheduler's donated
context with synthetic operating points and reports, not physical power
measurements. Run
`SWIFTC=swiftc sh check-energy-profile.sh` for the nonallocating three-ISA
object check.

A kernel with more than one CPU does not send its switches through that
serialized book. It makes an `EnergyRunBook` over pinned, cache-line aligned
memory and a ledger with `EnergyLedger(id:accounts:runs:counters:)`. Each CPU
then accounts its own runs: `switchCPU` at dispatch and idle,
`frequencyChanged` when it observes an accepted performance-frequency change,
`settle` on its scheduler tick. The frequency composition supplies that
boundary at the exact accepted register write when the CPU writes its own
request; in a cluster one write changes, every other member observes the
accepted shared frequency on its own pending-write pass, because only that
CPU may touch its accounting. Neither request publication nor a refusal is a
boundary, and the frequency reported is the certified frequency of the point
accepted. A switch touches the CPU's own slot and the cells of the two
processes involved, with atomic additions and no lock. The ledger takes what
the cells hold when an account is sampled or closed, so a sample holds
everything up to each CPU's last boundary, and a closed process's summary
contains every boundary observed before it left the CPUs. An account cannot
close while a CPU runs for it, and a token of a closed account charges
nothing. Driver reports still go through the ledger.

`EnergyAccountingMachine` joins this to the scheduler: wrapped around a CPU's
`SchedulerMachine`, it ends the run in `endCPUAccounting` and begins the next
in `beginCPUAccounting`, for the process of the charging thread. The
composition supplies an `EnergyDispatchBinding` (Monotonic time, the thread's
account, the CPU's frequency), calls `settleEnergy()` from the tick and
passes the machine itself as the `FrequencyWriteObserver` when
`KernelFrequencyComposition` programs or applies a performance request. The
observer's accepted control-point frequency reaches `frequencyChanged(to:)`
directly rather than being re-read through the binding.

### CPU energy model from firmware (§26.5, §12.7)

On a devicetree machine `deviceTreeOperatingPoints` (product
`TarwinPowerFirmware`) reads every `operating-points-v2` table and each CPU's
`operating-points-v2`, `dynamic-power-coefficient` and `capacity-dmips-mhz`
into pinned storage: the tables with their points ascending in frequency,
one `DeviceTreeCPUOperatingPoints` per kernel CPU, and the `energyPoints` and
`energyRanges` that `CPUEnergyModelSet` takes as they are (PW-072). `opp-hz`
is bounded to the binding's 32 clock entries, with the first rate used as the
CPU frequency (PW-215). A point's
power is its `opp-microwatt`, otherwise coefficient × V² × f; a point with
neither is left out of the model, so time at its frequency is unmodelled
(PW-073). The point row also preserves the immutable position and count of
every `opp-microvolt` cell. `voltageCell` reads one exact cell and
`voltage(supply:supplyCount:)` resolves the flattened payload only after the
composition supplies the regulator count: one cell per supply means fixed
targets, while three cells per supply means target/minimum/maximum triplets
in supply order. Ambiguous cardinalities and inverted or zero selected ranges
return nil rather than becoming a regulator request. The immutable position
and count of `opp-microamp` and `opp-microwatt` are likewise exact, with zero
preserved as the binding's not-required marker and cardinality resolved
against the same composition-supplied supply count. Per-supply power remains
available beside the summed `statedMicrowatts` used by the energy model; an
all-zero power property is valid redundant evidence and supplies no stated
power rather than being malformed. The energy model keeps PW-073's narrower
one-supply voltage-target rule (PW-213). Named `opp-microvolt-<name>`,
`opp-microamp-<name>` and `opp-microwatt-<name>` properties are preserved as
exact immutable property-name and value positions in caller-pinned rows, with
`variantNameRange` exposing the suffix bytes a composition can enumerate; if
firmware uses them and the rows cannot be written, the decode fails rather
than silently choosing the wrong electrical regime. `electricalEvidence`
applies the binding's per-point rule independently for voltage, current and
power: a matching suffix on the same point wins, otherwise that point's
unnamed property is the fallback (PW-220).
`deviceTreeCopyOperatingPointsWithElectricalVariant` resolves a platform's
selected name into a fixed effective point slice, recomputing the legacy
one-supply target and stated-power sum only from the selected evidence. A
composition that selects a variant projects the complete decoded point table
once before hardware-variant frequency or energy conversion; the boot
decoder's own energy output remains the unselected fallback model. The
projection validates the complete input and may be performed in place over
the input's leading storage (PW-221).
Malformed tables refuse the read with a `DeviceTreeOperatingPointFailure`
(PW-074). For the scheduler, `firmwareCapacity` gives each CPU's capacity
evidence and `deviceTreeSchedulerPowerStates` its firmware power states
(PW-075). A point that also states `opp-level` carries that firmware
performance level. Several points may state `opp-suspend`;
`deviceTreeSuspendOperatingPoint` applies the binding's highest-frequency
selection without allocation (PW-216). `opp-shared` is exact presence-only
boolean evidence, with a valued or repeated property malformed (PW-217).
`deviceTreeFrequencyControlPoints` turns one CPU's ascending points into the
actuator's `FrequencyControlPoint` table without inventing a control value
(PW-158). Exact `opp-supported-hw` cells remain available in every decoded
point; `deviceTreeCopySupportedOperatingPoints` compacts the slice available
to one hardware variant under the binding's per-level subgroup mask rule, and
`deviceTreeOperatingPointEnergy` converts such an ascending slice with the
same stated/dynamic power arithmetic as the boot decoder (PW-209). The
binding's complete flattened matrix shape is preserved: as many as 32
subgroups of as many as four levels, or 128 cells, while evaluation refuses
a hierarchy deeper than four or a grouping with more than 32 subgroups
because those shapes are not representable (PW-214). On a tree
that uses the property, the boot decoder's complete energy output is evidence
about every firmware point rather than the chargeable model of one silicon
variant. `deviceTreeSupportedOperatingPointEnergyModel` performs that
variant projection into CPU-indexed ranges in two fixed-storage passes:
it validates every table reference and exact output requirement first,
filters unsupported points without materializing them, leaves powerless
supported frequencies unmodelled, gives tabless CPUs empty ranges and shares
one table slice while the same coefficient key remains current.
`deviceTreeSupportedOperatingPointEnergy` is the single-slice primitive
(PW-210). `deviceTreeSupportedCPUOperatingPoints` is the corresponding CPU-row
projection for capacity formation: it preserves table, point and coefficient
evidence while replacing the maximum frequency with the highest supported
frequency, so `capacity-dmips-mhz` is never scaled by a point available only
to another variant; powerless but supported frequencies still count as
frequency evidence (PW-212). Run
`swift test --filter DeviceTreeOperatingPointTests` (encoded
trees checked against `CPUEnergyModelSet`, tarwin-sched's dynamic-power
formula and its capacity and frequency model builders, hardware-variant
filtering and model formation, malformed subgroup evidence, control conversion
measured at 256 and 4,096 points, and the read measured on 16 and 4,096 CPUs)
and `SWIFTC=swiftc sh check-firmware-profile.sh`.

### CPU idle states (§26.1, §12.7)

`CPUIdleStateSet` holds every CPU's idle states over caller-pinned tables, in
firmware order. Make each `CPUIdleState` from the firmware form the machine
has: a devicetree `idle-states` node (with `psciSuspendLosesContext` or
`sbiSuspendLosesContext` for its parameter), an ACPI `_LPI` entry or an ACPI
`_CST` entry; a devicetree CPU's table starts with
`CPUIdleState.architectural`. CPUs of one cluster may share a slice.

On a devicetree machine `deviceTreeIdleStates` (product
`TarwinPowerFirmware`) reads those tables from the tree: the nodes of
`/cpus/idle-states` and each CPU's `cpu-idle-states`, for PSCI or SBI, in the
kernel's CPU order (the hardware identifiers tarwin-boot's `treeProcessors`
reports), into pinned `states` and `ranges` that `CPUIdleStateSet` takes as
they are. It allocates nothing and reads the tree twice; a malformed table is
refused with a `DeviceTreeIdleFailure`, never read in part (PW-060, PW-061).
`deviceTreeThermalZones` hands each zone of `/thermal-zones` to the board
with its trips, for `registerFirmwareZone` and `thermalFreshnessWindow`
(PW-062). Run `swift test --filter TarwinPowerFirmwareTests` (the tests
encode trees and check the decoded tables against `CPUIdleStateSet`, the
scheduler's governor and `ThermalZones`, and measure the read on 16 and 4,096
CPUs) and `SWIFTC=swiftc sh check-firmware-profile.sh` for the non-allocating
three-ISA object check.

On an ACPI machine `acpiIdleStates` (product `TarwinPowerACPI`) reads the
same tables from the namespace tarwin-device's `AcpiInterpreter` loaded. The
kernel's CPUs are given as their ACPI processor UIDs (the MADT's), each
matched to the one `Processor` object or `ACPI0007` device whose own `_UID`
is that integer (PW-064). A processor's `_LPI` is read and flattened with
the `_LPI` of every `ACPI0010` container above it, as the platform-coordinated
mode defines: a container state is offered together with each processor
state that enables it, the two wake latencies added, the longer residency
kept, and context lost when either loses it (PW-065). A processor without
`_LPI` has its `_CST` read. An entry register is an `IdleEntry` only when the
processor given by `AcpiIdlePlatform` can enter it: on Arm the wait or a PSCI
power state, on RISC-V an SBI suspend type, on x64 a MONITOR/MWAIT hint the
processor's CPUID leaf 5 reports or a port read; any other register is no
state, and C1 through one is the halt (PW-066). The wait is put before a
table that does not start with a state keeping the timer and the context. A
`_CST` latency is ACPI's word-width field and power its dword-width field,
so values outside those widths are malformed rather than very large states;
two entries naming the same C-state register address are malformed as ACPI
requires rather than a choice between duplicate states. A malformed package,
a failed method or a kernel CPU without exactly one processor object refuses
the read with an `AcpiIdleFailure` (PW-067, PW-290).
`acpiIdleStatesWithOrigins` publishes the same tables plus one origin per
flat state: an inserted architectural wait, an `_LPI` state, or the exact
zero-based `_CST` entry that survived filtering and any insertion of the
architectural wait. That origin is the composition's join key for `_CSD`
evidence (PW-288).
`acpiIdleDependencyDomains` decodes each processor's variable-length `_CSD`
into fixed per-CPU rows plus a flat dependency table in the kernel's CPU
order (PW-287). Every six-field dependency package carries its zero-based
`_CST` state index, domain, coordination and processor count; one C-state
may belong to several domains, duplicate statements remain in firmware
order, and an index must name a structurally valid entry of the same
processor's `_CST`. Domain consistency is scoped by C-state index and
domain: processors sharing one such domain must agree exactly, reusing a
domain number for another C-state is distinct evidence, and the distinct
kernel processors in a domain may not exceed firmware's processor count.
Each CPU row carries the namespace node and the half-open flat-output slice
used to join the evidence with `acpiIdleStates`; a processor without
`_CSD`, or with an empty one, enters idle independently. Every CPU and
domain validates before the first output write, so malformed firmware or
insufficient capacity publishes nothing. The decoder preserves evidence
only; it does not decide how a coordination kind constrains the scheduler.
`AcpiIdleDependencyBinding` joins those rows with state-origin tables over
pinned memory without allocating: raw `_CST` indexes resolve to the indexes
of the filtered enterable-state table, dependencies on dropped C-states stay
queryable but inert, and architectural-wait or `_LPI` states are independent
because `_CSD` cannot describe them (PW-289).
`AcpiIdleDependencyDomainIndex` is the inverse membership index those rows
need before a coordination rule can be evaluated (PW-292). It normalizes
unique `(C-state index, domain)` pairs once in CPU order, separates firmware's
domain width from the kernel-run members it can enumerate, collapses duplicate
statements only for membership and validates the same cross-processor
agreement before publishing pinned output. Lookup and membership tests are
allocation-free binary searches over sorted domain rows and ascending member
slices, so adding unrelated CPUs does not make an idle decision scan the
machine; construction is cold-boot work and remains outside the idle path.
The index still preserves evidence rather than inventing policy: the meaning
of software-all, software-any or hardware-all coordination remains the idle
composition's.
`acpiIdleResourceDependencies` decodes the singular root processor
container's `_RDI` into fixed rows indexed exactly as that container's `_LPI`
state packages, including disabled states, plus a flat table of resolved
power-resource references (PW-284). A nested-container, processor or
ordinary-device `_RDI` is ignored unevaluated as ACPI requires; multiple
top-level containers or a kernel processor outside the root make present
`_RDI` evidence unsupported rather than partially usable. Every dependency
package preserves firmware order, duplicates and empty rows. References are
classified structurally as traditional when `_ON`, `_OFF` and `_STA` all
exist as zero-argument methods or passive when none exists, with a partial
surface malformed. `AcpiIdleResourceRuntime` is the serialized live accounting
behind that immutable evidence (PW-286): it direct-indexes device references,
external wake/enumeration/reset/platform retentions and traditional on/off
evidence, applies committed device power transitions all-or-nothing with
duplicate `_PRn` references counted once, releases hot-row uses in D3cold,
refuses off evidence while references remain, and distinguishes an enterable
state, an OS-initiated block and platform-coordinated demotion. Its admission
cost follows the dependency row rather than namespace capacity. The whole
decode shape validates before output publication and the read is measured at
32 and 1,024 dependency references and at 32 and 512 unrelated namespace
devices. `acpiThermalZones`
hands every `ThermalZone` object to the board with its
`_CRT`, `_HOT`, `_PSV` and `_AC0`…`_AC9` trips and its `_TZP` period, and
`acpiThermalTemperature` evaluates a zone's `_TMP` for `ThermalZones.record`
(PW-068). A nonzero `_RTV` flags the zone's values as relative to a basis
firmware does not publish — ordering inside the zone still applies because
the policy is comparison-only, but the composition never publishes the
zone's numbers as temperatures — and `_NTT` decodes as the notification
granularity in decikelvin, a delta and never a threshold; a non-integer
`_RTV` or a malformed `_NTT` fails the zone closed (PW-190).
`acpiProcessorErrorPolling` reads every kernel CPU's `_PPE` in kernel CPU
order, preserving the processor node and three distinct meanings exactly: no
object is no override of CPEP evidence, integer zero is firmware's explicit
do-not-poll statement, and any other integer is the exact millisecond upper
bound recommended for corrected-platform-error polling (PW-285). The whole
scan validates before publication so a malformed Bus Check re-evaluation
cannot corrupt the live generation, and its cost is measured at 16 and 128
processors. `acpiPerformanceStates` reads the CPU energy model there: each
processor's `_PSS` (megahertz and milliwatts as hertz and microwatts,
ascending in frequency, a state without stated power left out of the model)
into the `energyPoints` and `energyRanges` that `CPUEnergyModelSet` takes,
with one `AcpiCPUPerformance` per kernel CPU carrying its `_PCT` control and
status registers, its `_PSD` domain and coordination type, and its `_CPC`
(revisions 1 to 3) as `AcpiCollaborativeControl`, whose entries are numbers
or the registers the port reads (PW-076 to PW-078). `acpiPerformanceLimit`
evaluates a processor's `_PPC` to the highest frequency firmware allows now,
`acpiPerformanceDepthLimit` evaluates the positional `_PDL` passive-control
floor and `acpiPerformanceControlRange` joins the two with `_PPC` precedence
when firmware contradicts itself (PW-195),
`acpiSchedulerPowerStates` gives the scheduler's firmware power states and
`AcpiCollaborativeControl.firmwareCapacity` its CPPC capacity evidence.
`_CPC` evidence is the complete revision 1…3 control vocabulary (PW-194):
performance-reduction tolerance, the feedback time window, counter
wraparound, the sticky performance-limited register and the autonomous
selection, activity-window and energy-performance-preference controls beside
the levels, counters and frequencies. Register-only entries reject nonzero
integer control values, while integer zero remains the unsupported marker.
Register widths are validated against the contract: scalar performance
controls 8…32 bits, feedback and wraparound counters 32/64 bits, the
activity window exactly ten bits and energy preference 4…8 bits, with
minimum/maximum performance implemented only as a pair. Pure CPPC arithmetic
decodes performance-limited bits without masking
reserved input, computes 32/64-bit wrapping counter deltas and
overflow-checked delivered performance, and encodes/decodes autonomous
activity windows exactly without rounding. Desired Performance may be absent
only with integer-one Autonomous Selection Enable; whether that immutable
autonomous form is permitted additionally requires the machine's CPPC2
permission, exposed by `desiredPerformanceMayBeAbsent` rather than guessed
inside the package decoder (PW-282). Register access and autonomous policy
remain machine composition. The platform-wide permission for CPPC2 and the
other power interfaces is negotiated by `acpiPlatformOscNegotiate` (PW-281):
query invocations reduce the offer to firmware's exact acknowledgement until
it converges, a control invocation carries only that converged offer, and the
final grant is taken only from the control answer. Request, UUID or revision
failures grant nothing while capabilities masking keeps its exact partial
meaning; `acpiPlatformOsc` remains available when composition needs the
single invocation boundary itself. `AcpiPlatformOscNegotiationState` carries
the sequence across capability-change notifications and S4 wake: every later
negotiation preserves control bits already granted, because ACPI provides no
way to relinquish them, while an empty new offer remains valid as the exact
renegotiation of that existing control (PW-283); Notify 0x08 is exposed as
exactly that renegotiation event and no other value is reinterpreted.
`AcpiPerformanceEventTable` routes processor `Notify` events with fixed
node/CPU/cluster chains: Notify 0x80 re-reads `_PPC`, aggregates the lowest
valid limit over a coordinated frequency cluster and invalidates the cluster
input when firmware says the limit changed but no trustworthy replacement
evaluates; Notify 0x81 through 0x85 keep their distinct idle, throttling and
CPPC meanings for their owning compositions (PW-164). Runtime CPPC input is
not limited to integer packages: `acpiResolveCollaborativePerformanceLevels`
resolves integer and register-backed highest, nominal, lowest-nonlinear,
lowest, guaranteed and reference performance plus revision-3 frequencies as
one atomic numeric snapshot through the machine's register-port closure, and
the event table keeps that valid snapshot beside the processor binding. After
Notify 0x83 or 0x85 the composition re-evaluates `_CPC` when the object is
dynamic through `acpiEvaluateCollaborativeControl` and calls
`refreshCollaborative`; the runtime evaluator uses the same revision 1...3
shape, register-width, ordering and absent-desired contract as the boot scan
and returns the complete replacement control rather than merging fields
(PW-239). Valid replacement input reports
highest/guaranteed changes atomically, while an unevaluable object or
unreadable register clears the valid snapshot rather than letting stale
capacity or sustained-performance evidence run the machine (PW-202). Feedback
has the same register-evidence boundary (PW-240):
`acpiReadCollaborativeFeedbackCounters` extracts the exact 32/64-bit reference
and delivered counter fields in one fixed reference-then-delivered order,
`acpiResolveCollaborativeFeedbackScale` resolves the reference counter's rate
(with zero or absent Reference Performance falling back to Nominal
Performance) and the rollover bound, and `acpiResolveCollaborativeFeedback`
computes one measurement from an explicit beginning/ending pair, while
`acpiReadCollaborativePerformanceLimitation` extracts the sticky excursion
bits and rejects reserved input rather than masking it. The counter ratio's
modulo deltas are correct across one wrap; an interval longer than the stated
rollover bound fails closed, while zero is ACPI's never-wraps answer. The
integer performance quotient is truncating, with the exact deltas still
carried beside it. A zero-length interval, a non-advancing reference counter,
incomparable widths or an unrepresentable quotient is failure rather than
fabricated utilization. Choosing the actual sampling cadence and using
the measured performance remain power-policy composition. Legacy duty-cycle input
is represented separately: `acpiThrottlingStates` validates `_TSS`, `_PTC` and
`_TSD` into shared caller-pinned state slices, `acpiThrottlingLimit` evaluates
the positional `_TPC` ceiling, `acpiThrottlingDepthLimit` evaluates the
positional `_TDL` passive-control floor and `acpiThrottlingControlRange` joins
the two with the same power-limiting precedence (PW-195),
`acpiThrottlingStateIndex` chooses the greatest
certified percentage not above a policy ceiling, and
`AcpiThrottlingEventTable` consumes processor Notify 0x82 through fixed
node/CPU/domain chains. Coordinated domains aggregate their lowest valid
member ceiling and fail closed when replacement firmware input is unreadable
(PW-166). Device wake evidence is likewise decoded exactly rather than as the
inventory's boolean: `acpiDeviceWakeResources` walks every namespace device,
evaluates `_PRW` and `_S0W` at most once each, preserves fixed-GPE and
GPE-block forms, validates the deepest sleep and S0 device state numbers and
writes each device's ordered `PowerResource` references into flat
caller-pinned storage only after the whole namespace validates (PW-175).
Console buttons are split the same way: PNP0C0C/PNP0C0E scans preserve only
control-method power/sleep-button identity, FADT flag plus namespace
presence selects fixed hardware, control method or absence exactly, and
Notify arithmetic exposes 0x80 working-state requests and 0x2 wake
responsibility without deciding sleep-versus-off policy (PW-248).
Package references keep AML's exact root, caret, multi-name, upward-search
and forward-reference semantics through one shared resolver rather than
being mistaken for dotted textual paths (PW-181). `acpiDevicePowerResources`
separately decodes `_PR0`…`_PR3` into exact
D-state rows and flat power-resource references, preserving empty packages
and firmware order without executing `_PSn` state-control methods (PW-176).
The runtime control half is explicit rather than hidden in that read-only
decoder: `acpiDevicePowerState` validates `_PSC`, `acpiSetDevicePowerState`
invokes `_PS0`…`_PS3`, `acpiSetDeviceEnumerationPower` passes `_PSE`'s exact
boolean integer, `acpiDeviceWakeControl` prefers three-argument `_DSW` and
uses deprecated `_PSW` only when `_DSW` is absent, and power-resource
`_STA`/`_ON`/`_OFF` plus reset `_RST` validate their exact method shapes
(PW-179). Root system-power evidence is likewise exact: `acpiSystemPowerStates`
decodes `_S0`…`_S5` atomically, refusing a sleep-type byte outside the
three-bit register field or nonzero reserved DWORD bytes, `acpiTransitionToState` and
`acpiPrepareToSleep` validate `_TTS`/`_PTS`, `acpiSystemWake` decodes `_WAK`,
and `acpiSystemWakeSource` preserves the scope-dependent meaning of `_SWS`
only for root `\_GPE`, root `\_SB` or an `ACPI0006` GPE block device
(PW-180). Neither surface writes PM1 or hardware-reduced sleep registers;
the board primitive owns the point of no return. The system-state read is
measured at 16 and 1,024 unrelated root devices, so its fixed six-object
lookup cannot silently become a per-state namespace rescan. Malformed performance objects refuse the read with an
`AcpiPerformanceFailure` (PW-079).
A processor with `_CPC` alone has no energy model: CPPC states no power.
The board's part stays what only it knows: what a register's address means
on its processor (a model-specific register, a platform channel), telling
the firmware through `_OSC` that the OS takes `_LPI` before the read, the
CPUID leaf, and whether the local timer keeps counting. Unlike the devicetree decoders these
allocate, as the AML interpreter under them does; they run at boot and on a
thermal poll, never on the idle path. Run
`swift test --filter TarwinPowerACPITests` (definition blocks compiled by
`iasl` from `tests/AcpiFixtures`, regenerated with `regenerate.sh`, checked
against `CPUIdleStateSet`, the scheduler's governor and `ThermalZones`, with
the idle, performance, thermal and event-scan reads measured on 256 and
4,096 processors, zones, devices, controllers, descriptors and pins) and
`SWIFTC=swiftc sh check-acpi-profile.sh` for the three-ISA Embedded build.

`suspendState(cpu:capabilities:)` is the state a CPU is parked in for
suspend-to-idle and connected standby: its deepest state that the machine can
bring it back from, given whether a timer outside the CPU can wake it and
whether the architecture port restores context (`IdleCapabilities`). A
board's `SuspendPlatform` enters it in `parkSecondaryCPUs` and `parkBootCPU`.
`schedulerStates(cpu:capabilities:into:)` writes the same states, at the same
indices, as the `IdleState` values the scheduler's `selectIdleState` chooses
from while running; `state(cpu:index:)` then gives the entry method of the
chosen index.

`IdleResidencyBook` counts each CPU's completed stays per state and their
Boot-clock time: `enter` before the CPU idles, `leave` when it is back,
`residency` from any CPU for the power service. The tests run the scheduler's
own governor over the set and measure the idle path on 16 and 4,096 CPUs
(`swift test --filter IdleStateTests`). The conformance guest's
`power.10000-cycles` enters the suspend state on the QEMU machines (PW-059),
and `power.connected-standby` enters the same state through connected-standby
maintenance cycles (PW-127).
On this lab's QEMU 6.2 that is PSCI `CPU_SUSPEND` standby on aarch64 and the
architectural wait on x64 and rv64: the rv64 firmware QEMU 6.2 bundles
implements SBI 0.2, which has no `hart_suspend`. The SBI entry was run once
by hand with the same image under OpenSBI 1.4 (`-bios`), where the case
passed in the retention state; `check-power-guest.sh` does not do that. No
state that loses context or stops the local timer has been entered anywhere.

`CPUIdleStateSet.enterIdle(cpu:index:port:book:withdrawals:bootNow:)` is the
way a CPU goes into the state the governor or the suspend path chose
(PW-091, PW-092). The port (`IdleEntryPort`) is the architecture's; the path
counts the stay in the residency book and makes sure the CPU waits whatever
the port answers: a state firmware or the processor rejects is withdrawn for
that CPU and the CPU waits in the architectural state instead, a refusal
waits there once and keeps the state, and a wake that was already sent
returns without waiting. `withdrawUnenterable` withdraws at boot every state
the port does not admit, `schedulerStates(cpu:capabilities:withdrawals:into:)`
gives the governor the table without the withdrawn states, and
`IdleStateWithdrawals.reinstate(cpu:)` puts them back (after a firmware
update, say). A CPU has at most 64 states. `swift test --filter
IdleEntryPathTests` covers this and measures a pass on 16 and 4,096 CPUs.

The ports are in `power-ports` (`TarwinPowerPorts`, PW-093 to PW-096):

| Port | Architectural wait | Other states |
| --- | --- | --- |
| `ArmIdlePort` | WFI | PSCI `CPU_SUSPEND`, in the `power_state` layout firmware reports |
| `RvIdlePort` | WFI | SBI `hart_suspend` |
| `X64IdlePort` | MWAIT C1 | MWAIT hints CPUID leaf 5 reports; processor-control port reads where the board allows them |
| `X64HaltIdlePort` | HLT | processor-control port reads where the board allows them |

An x64 port is made for one pass of the idle loop with the wake value the
loop read. `X64IdlePort` exists only where MONITOR/MWAIT is usable; a waker
advances the CPU's wake word and sends nothing. `X64HaltIdlePort` is for
every other x64 CPU. Its wake is an `X64IdleInterruptWake`: the waker calls
`signal()` and sends the CPU an interrupt when that returns true, which it
does only while the CPU is waiting or about to. `_CST` states entered by
reading a processor-control port are admitted only when the board gives the
port an `X64PortReadIdle`, which says the processor keeps its caches
coherent in those states by itself; on `X64IdlePort` the waker then also
asks the wake's `needsInterrupt` after advancing the word.

In `power-ports`, `swift test --filter TarwinPowerPortsTests` covers what
each port admits, how it reads the architecture's answers and, with a waker
and an idle loop on two threads, that no wake is lost; `sh
check-embedded.sh` compiles each port for its target as non-allocating
Embedded Swift. HLT and port reads themselves are the architecture package's
`x64HaltWait` and `x64PortWait` (PW-124), so the exception entry recognizes
the waits the governor uses; `sh
tests/HaltIdleProbe/run.sh` boots a small kernel on QEMU that enters HLT and
port reads through `X64HaltIdlePort` and the idle entry path, emulated and
under hardware virtualization. The probe needs a swift.org toolchain's
Embedded Swift compiler: `EMBEDDED_SWIFTC` (or `SWIFTC`) names it when the
`swiftc` on `PATH` is Xcode's, and `EMBEDDED_CLANG` and `EMBEDDED_LLD`
override the compiler's sibling tools. QEMU has no processor-control port
that stops its CPU, so the probe shows everything around such a read and not
the stop itself. `sh tests/MwaitIdleProbe/run.sh` boots a small x64 kernel
on QEMU that enters architectural and table-described MONITOR/MWAIT states
through `X64IdlePort` and the idle entry path. The same probe gives the port
a validated `X64PortReadIdle` and its separate `X64IdleInterruptWake`, proves
that port reads are absent without either piece or with an overlapping settle
read, proves that an already advanced MWAIT word ends the pass before the
read, and executes quiet-port reads with and without the settle read and
buffer overwrite. The idle entry path also enters a table-described port-read
state, counts that one stay, and then falls to the table's MWAIT state when
the port-read and deeper unenumerated states are withdrawn. As on the Halt
machine those reads return at once under QEMU, so their evidence is the
production entry, accounting and timer interrupt left pending for the caller,
not the chipset stop. Where hardware virtualization
passes through a host CPU with the interrupt-break extension the port holds
the timer interrupt pending until the caller unmasks; QEMU's emulation cannot
execute that form, so there the same port is run with the taken-interrupt
delivery the processor really executes. `sh tests/Rv64IdleProbe/run.sh`
boots a small rv64 kernel
on QEMU that enters WFI and SBI `hart_suspend` through `RvIdlePort`; its
firmware stand-in really discards the hart in a non-retentive state, so the
probe proves admission, firmware-error rejection, context loss and register
restoration on the port the kernel uses. `sh
tests/Aarch64IdleProbe/run.sh` does the same for WFI and PSCI `CPU_SUSPEND`
through `ArmIdlePort`: its EL3 stand-in really discards the CPU for a
power-down state, proving admission, reserved-parameter rejection,
firmware-error rejection, context loss and register restoration on the port
the kernel uses. The conformance guest's `power.10000-cycles` enters
the suspend idle state through the kernel's own entry path
(`CPUIdleStateSet.enterIdle` over a machine `IdleEntryPort`, with the
states the port cannot enter withdrawn before the first cycle, PW-126), so
the on-target run exercises withdrawal, residency accounting and the
architectural fallback exactly as the kernel runs them.

### Cluster frequency hardware (§26.4 rule 1, §12.7 rule 1)

`ClusterFrequencyActuator` is the `SchedulerFrequencyHardware` of a real
target: what `ClusterFrequencyControl.apply` calls to put a cluster at an
operating point, and so what makes a thermal ceiling take effect. Build it
once at boot over pinned memory (`byteCount(clusterCount:cpuCount:)`) from
three tables: each cluster's `FrequencyClusterDescription`, each kernel CPU's
cluster (`noCluster` for a CPU that is not driven), and the
`FrequencyControlPoint`s, which pair every frequency the scheduler may name
with the value that requests it and its transition time. `failure(...)` says
why a description cannot be used.

A request is written by the CPU it is for. `requestFrequency` writes on the
calling CPU when it belongs to the cluster, publishes the request and prompts
the cluster's other running CPUs through `FrequencyActuatorCPUs.prompt` (the
reschedule interrupt). Every CPU calls `applyPending(cpu:)` on itself at the
start of a scheduler pass, on leaving idle and when prompted; with nothing
new it costs two loads. Call `invalidate(cpu:)` when a CPU comes online or
returns from a state that lost its registers. `status(cluster:)` reports the
requested frequency, how many CPUs have yet to write it, and whether a port
refused it, in which case the ceiling is not in force and the thermal order
moves to restricting work. A cluster whose `_PSD` lets any CPU write for all
(`.anyCPU`) is written once; otherwise every CPU writes (decision PW-097).

The port, `PerformanceRequestPort`, is the architecture's:

| Target | Port | Request goes to |
| --- | --- | --- |
| x64 | `X64PerformancePort` (`power-ports`) | IA32_PERF_CTL, IA32_HWP_REQUEST, or the AMD P-state or collaborative request register, when CPUID has it (PW-098). `x64ProbePerformanceFeatures` reads that CPUID evidence on the kernel target and `x64EnablePerformanceControl` turns the control on per CPU (PW-223). |
| rv64 | `RvPerformancePort` (`power-ports`) | The SBI CPPC registers `_CPC` names; `rvPerformanceField` probes each (PW-099). |
| aarch64, and any memory register | `MappedPerformancePort` | A `_CPC` register in system memory or an SCMI fast-channel level word, mapped by the composition (PW-100). |

`PerformanceRegister` is a register as firmware describes it;
`CollaborativePerformanceScale` turns frequencies into collaborative
performance levels. From ACPI, `TarwinPowerACPI` gives the pieces:
`acpiFrequencyControlPoints` (a `_PSS` table's control values),
`acpiFrequencyCoordination` (`_PSD`), `acpiCollaborativeScale` and
`acpiCollaborativeRequest` (`_CPC`). The collaborative request is the complete
writable register inventory — desired/minimum/maximum performance, reduction
tolerance and time window, CPPC/autonomous enables, activity and
energy-preference controls, and the sticky-limit clear — not only a desired
value (PW-194). `acpiFrequencyClusters` forms the
actuator's three tables from the decoded `_PSS`/`_PSD` machine: the CPUs of
one `_PSD` domain share a cluster only while they share the same decoded
state slice, `SW_ANY` becomes the one-write coordination, every other CPU
forms an independent cluster even when it shares the copied control-point
slice as data, and a CPU without a `_PSS` control interface is `noCluster`
rather than gaining an invented control (PW-160). On a devicetree machine
`deviceTreeFrequencyClusters` forms the actuator's three tables from the
operating-point read: one cluster for the CPUs of an `opp-shared` table
(the binding proves they switch together, not that one control write is
enough, so every member conservatively writes), one cluster per CPU when
the table is shared only as data, one copied control-point slice per used
table, and `noCluster` for a CPU with no table or whose table cannot be
requested because a point states no `opp-level` (PW-159). When the tree uses
`opp-supported-hw`, `deviceTreeSupportedFrequencyClusters` applies that
variant projection before control formation: unsupported points are absent
and cannot make a table undriven by lacking a level, while a supported
level-less point or a table with no supported points remains `noCluster`.
Usable tables are still copied once, shared clocks still conservatively use
every-CPU writes and unshared users remain independent clusters over the
copied slice (PW-211). The formation
validates before writing, copies no shared table twice and stays proportional to the
CPUs, tables and points at 4,096 independent CPUs.

Not admitted: `_PCT` control through an I/O port, and registers in a platform
communication channel (most ARM server `_CPC` tables), whose transaction
cannot run under the scheduler lock. Such a CPU is not driven and keeps its
firmware's frequency management. There is no SCMI message transport here
either: a devicetree machine is driven only where its firmware offers a fast
channel.

Tests: `FrequencyActuatorTests` and `PerformanceRegisterTests` (including the
scheduler's frequency pass bringing a ceiling into real register memory while
its accepted frequencies reach the energy observer, shared-frequency
observation on every member's own pass, CPUs on their own threads converging
on the last request, and request and pass cost on 16 and 4,096 CPUs),
`AcpiFrequencyControlTests` (including domain
formation and its 64/4,096-CPU scaling), `AcpiThrottlingTests` (exact state,
register, positional-limit and domain semantics plus malformed-input,
invalidation and 64/1,024-processor event-dispatch scaling), and in `power-ports`
`X64PerformancePortTests` and `RvPerformancePortTests`. `sh
power-ports/check-embedded.sh` compiles both ports for their targets and
assembles the SBI calls. `sh
power-ports/tests/Rv64PerformanceProbe/run.sh` boots a small rv64 kernel on
QEMU against a machine-mode SBI CPPC stand-in and makes requests through
`RvPerformancePort` itself: firmware probing bounds each field, the maximum
write reaches firmware before the desired write with its value intact,
over-wide requests never reach firmware, a desired-register refusal follows
the maximum write, a maximum-register refusal suppresses the desired write,
and the working target still requests after those refusals. `sh
power-ports/tests/Aarch64PerformanceProbe/run.sh` boots the production
`MappedPerformancePort` on bare-metal aarch64 QEMU. QEMU's virt machine has
no SCMI fast channel, so the probe maps ordinary RAM where a kernel would
map the channel registers and proves the port's real embedded accesses:
byte, word, double-word and quad-word units, read-merge-write field
preservation, refusal before a partial write, maximum-before-desired
ordering, maximum-only operation and whole-register writes. `sh
power-ports/tests/X64PerformanceProbe/run.sh` boots the production
`X64PerformancePort` on bare-metal x64 QEMU. CPUID decides which Intel or
AMD request registers the processor model admits; every admitted register is
enabled through the port, refuses an over-wide control before changing,
receives a changed control in exactly its field with surrounding bits
preserved, and is restored with its enable register where that enablement is
reversible. When the model implements IA32_HWP_REQUEST the probe also runs
the collaborative desired-plus-maximum target through the production port:
both fields change in one exact write after width validation, and a
maximum-only target then changes the cap without replacing the desired field
(PW-234). A model with no admitted control, or one that enumerates a
control without implementing its register, is explicit non-evidence rather
than a passing test (PW-222).

`HostedFrequencyActuator` in `TarwinPowerHosted` is the hosted kernel
composition's actuator (PW-130). Once the hosted machine's clusters and
performance request registers have been described, it owns the pinned control
tables and actuator memory, adapts the machine's register write to
`PerformanceRequestPort`, and uses the machine's reschedule interrupt for the
other CPUs' `applyPending` passes. A cluster with no request register keeps
its cluster number but is not driven. `HostedFrequencyActuatorTests` runs the
actuator against the real hosted machine: shared and per-CPU registers,
remote convergence, register loss and invalidation, refusal and retry, and an
undriven cluster.

`EnergyFrequencyActuator` wraps the actuator in the
`SchedulerFrequencyHardware` interface the governor already consumes. The
wrapper keeps the scheduler contract unchanged while routing every accepted
frequency and its certified control point to the composition's inout
`FrequencyWriteObserver`: synchronously for the CPU that made and wrote a
request, and from each CPU's own pending-write pass for a remote per-CPU
write or a shared write another member made. This is how ordinary governor
frequency selections reach process-energy accounting without asking
tarwin-sched to know about power accounting.

`KernelFrequencyComposition` in `power-kernel` is the machine-facing half
above that actuator (PW-157). The platform still owns the governors,
scheduler serialization and enforcement installation through
`KernelFrequencyClusterAccess`; the composition centralizes the behavior
that must not diverge: continuous service, firmware and thermal ceilings
round down to the actuator's certified control points, a thermal or policy
maximum no point can satisfy refuses before a write, enforcement evidence is
positive only when the exact rounded request has converged on every CPU that
must write it without a current refusal, and scheduler enforcement enters
through the same access boundary. Firmware input is separate mandatory
state: `firmwareFrequencyCeiling` installs or clears it independently of
the service policy ceiling, rounds only the hardware request, and treats a
ceiling no certified point can satisfy as installed but unprogrammable so
the governor grants no new dispatch slice rather than running above a limit
firmware withdrew. `invalidateFirmwareFrequencyCeiling` is the distinct
input-lost state after a failed dynamic re-read: it neither clears firmware
policy nor trusts the stale number, and dispatch remains closed until a
valid ceiling arrives (PW-163). Its write-observing overloads are the
energy-accounting boundary of §26.5: a synchronous request notifies the
calling CPU's inout observer only after its register accepts,
`applyPendingFrequency` notifies a CPU's observer only after its own register
accepts or, in a shared-write cluster, when that CPU first observes another
member's accepted shared write. Neither a refusal nor a frequency the CPU
already observed produces a boundary. The notification carries the certified
frequency, so `EnergyAccountingMachine` charges the new interval from exact
control-point evidence. `swift test --filter FrequencyCompositionTests` runs
that behavior against the real
actuator over a register model and measures the ceiling operation at 16 and
4,096 machine CPUs. No platform kernel composition pins this frequency
composition with an x64 or rv64 actuator yet. The rv64 port has written SBI
CPPC registers through the probe
above, whose firmware stand-in supplies the extension QEMU's firmware does
not; the x64 port still has no machine register evidence because QEMU's CPUs
have none of its request registers.

### Thermal-pressure propagation (§26.4)

The nested package `thermal` (product `TarwinThermal`) is the fixed-capacity
fan-out above the zone registry and below the kernel composition and power
service. `ThermalPropagationTable` numbers compact frequency clusters
directly and propagates one evaluation in two phases: first every cluster's
governor programs its frequency ceiling, then the resulting per-cluster
decision installs scheduler class enforcement. This keeps the specification's
frequency-before-class order at machine scope. `frequencyKept` is positive
evidence from the frequency pass; without it the decision escalates to the
next enforcement band internally while the measured band visible to processes
is unchanged. `refreshFrequencyEvidence` recomputes one cluster when later
hardware evidence arrives or is lost, without inventing a new thermal state.

`ThermalPressureBroadcaster` carries the same visible state to
System-channel subscribers. Publication under the thermal serialization only
links subscribers into a pending ring; a later bounded `drain` offers at most
its limit the newest state. Backpressure goes to the tail, superseded
transitions coalesce because pressure is state rather than a journal, gone
channels retire immediately, and process teardown follows owner hash chains.
`ThermalChangedEventWire` owns the exact 32-byte version-1
`thermalChanged` event encoding. `PowerPageWriter.publishThermalEvaluation`
uses the fail-closed visible band for the power page, never the stricter
internal escalation caused by unenforced frequency hardware.

Run `swift test --filter TarwinThermalTests` in `thermal/` (behavior, wire
parity with the independent LibTessera decoder, power-page revision and scale
benchmarks) and `SWIFTC=swiftc sh check-profile.sh` there for the
non-allocating three-ISA object check. The composition still owns the channel
objects, governors, frequency hardware, scheduler coordinators and locks.

### The kind of machine (§26.1, §26.4 rule 3)

`MachineForm` says what the firmware calls the machine. Read it once at boot
with `deviceTreeMachineForm(tree)` (the root's `chassis-type`) or
`fixedAcpiMachineForm(fadt)` (the FADT's preferred profile), both in
`TarwinPowerFirmware`, and build `SystemSleep(…form:)` and call
`ThermalZones.evaluate(now:form:)` with it: connected standby is offered on
mobile forms and skin zones count on handheld ones (PW-089). A description
that says nothing is `unspecified`, neither; one that cannot be read is
refused with a reason (PW-090).

## The Power resource's policy

The `TarwinPowerPolicy` product is the kernel side of what the `Power`
resource grants its holder, the power service (Tarwin §9.4): system sleep,
restart and shutdown, CPU and device power policy, and the dedicated polling
CPUs of §10.5 rule 2. Make a `PowerAuthority` from the resource object the
caller presented and the kernel's `ResourceDirectory`; it exists only for the
registered resource of kind `Power`, and every operation the power service
asks for takes one.

Pin one `PowerResourcePolicy` over one `PollingAllowanceSlot` per CPU and a
power-of-two bucket table at least that large. `allowPolling` records that a
system-service process may have one CPU poll its rings; `withdrawPolling`,
`processExited` and `cpuOffline` end the allowance and return what the caller
then revokes in tarwin-ipc's `RingPollDirectory`. Hand
`DedicatedPollingPolicy(pinned:)` to `grantRingPolling` as its
`RingPollingPolicy`. Every one of these is constant-time whatever the number
of CPUs.

`admitSleep`, `suspend`, `recoverSleep`, `shutdown` and `recoverShutdown` run
`SystemSleep` and `SystemShutdown` one transition at a time (`transition`
says which). While one is in progress no CPU may poll: call
`suspendRingPolling` after admission until it returns zero (a CPU with polled
rings first hands them back on its own next pass), and `resumeRingPolling`
once the policy is running again. `selectWakeSource` is the power service's
choice among the wake sources drivers registered, `revokeWakeLock` ends a
process's assertion, and `setFrequencyCeiling` puts a ceiling on a cluster's
`ClusterGovernor` that can lower, and never raise, what the thermal band
allows.

Run `swift test --filter TarwinPowerPolicyTests` (the tests drive the real
`RingPollDirectory`, `ResourceDirectory`, `SystemSleep` and `SystemShutdown`,
and measure the polling operations on 16 and 4,096 CPUs) and
`sh check-policy-profile.sh` for the non-allocating Embedded build on the
three ISAs. The power service reaches these operations through the
train-private calls of banks `0x10920` to `0x10980` below; no kernel
composition pins the policy yet.

### The hosted machine as the suspend platform

The `TarwinPowerHosted` product makes tarwin-arch-hosted's machine a
`SuspendPlatform`, so a hosted kernel runs the same suspend path as a board
(PW-063). Make one `HostedWakeSources(machine:gate:lines:)` with the
controller's pinned gate and the lines that wake the machine (routed to the
CPU that suspends it), call its `interrupt(_:)` from the machine's interrupt
handler for every interrupt, and give `HostedSuspendPlatform(wake:gate:devices:)`
your `HostedDevicePower` for the power plane. Then `SystemSleep.suspend(_:on:)`
and `runSuspendCycles` park the other virtual CPUs, put memory into
self-refresh and idle the calling CPU until the wake alarm, a wake line or
`HostedWakeSources.signal` ends it. It is a host target (threads, an array of
lines), not part of the Embedded kernel build.

The machine's interrupt handler offers every interrupt to `interrupt(_:)`, so
its cost while the machine runs — all but a sliver of its life — is one atomic
load of the armed token; a line is scanned against the wake lines only while a
suspend is armed (PW-128).

`swift test --filter TarwinPowerHostedTests` runs the §34.1 cycle runner over
a four-CPU machine, wakes by line and by a non-interrupt producer, a CPU that
never parks, and measures a cycle's cost beyond its sleep on 2 and 8 CPUs and
one interrupt's cost while running at 8 and 512 wake lines.

### The hosted suspend platform on the kernel's clocks

The nested package `hosted-clocks` (product `TarwinPowerHostedClocks`) joins
that platform to tarwin-time's `HostedTimekeeper` (PW-086 to PW-088). Give
`HostedClockedSuspendPlatform(base:keeper:powerResource:timers:)` the platform
above, the machine's timekeeper, the `Power` resource word the timekeeper was
booted with and your `HostedSleepTimerTables`: `include` adds every timer queue
and timer-object table to the sleep's `SystemSleepTimers`, and `systemSlept`
hears how long the system slept before any other CPU runs. Admit with
`SystemSleep.admit(_:on:locks:alarms:…)`, which asks the platform what its
tables owe; `suspend(_:on:)` then converts the wake instant with the published
clocks, stops `Monotonic` for the boot CPU's idle and leaves `Boot` counting.
`lastPark` reports the slept time or why the CPU did not idle. The package is
separate because SwiftPM names local packages by folder and two are `hosted`.

`swift test --filter ClockedSuspendTests` in `hosted-clocks` covers the two
clocks across a sleep, a kernel wake timer and a timer-object table ending it,
tables that refuse it, another wake source, a missing `Power` resource, the
§34.1 runner on these clocks, and the cost of asking the tables with 4 and
60,000 timers armed.

## Devices in a transition (§26.3)

The `TarwinPowerDevices` product connects system sleep and shutdown to the
kernel's device registry and the DeviceKit manager.

`DevicePowerPlane(registry:extra:devices:edges:index:)` builds the power
plane of the registry's current revision into pinned storage: one node per
device, each depending on its parent, plus the dependencies DeviceKit's
platform services supply (`DevicePowerDependency`, by registry identifier).
Build `SystemSleep` and `SystemShutdown` from its `nodes` and `dependencies`.
A plane cannot be built while a hot-plug is being reconciled, and
`isCurrent(registry)` is false once the registry has moved on: build a new
plane and new controllers then, and admit no transition on a stale one.
`node(of:)` finds a device's node in one probe run.

`deviceTreePowerDomains`, `deviceTreeClocks`, `deviceTreeResets`,
`deviceTreeInterconnects` and `deviceTreeRegulators` in
`TarwinPowerFirmware` are the boot-time readers for the firmware half of
those extra dependencies. The first four validate provider phandles and
specifier widths, preserve variable-length clock/domain/reset/interconnect
specifiers by immutable-tree offset and decode the consumer's names as
positions; reset decoding deliberately does not infer assert, deassert or
pulse semantics that belong to the reset-controller binding (PW-182), and
interconnect decoding likewise preserves the provider's exact path endpoint
cells without inventing a bandwidth policy (PW-191). The regulator reader
treats every enabled consumer's
`<supply>-supply` property as one exact single-phandle link, preserves the
supply prefix as its position and includes chained regulator inputs such as
`vin-supply`, so a regulator depends on the rail feeding it just as a device
depends on the rail feeding the device. All five report providers and
references in caller-pinned fixed storage.
`deviceTreeFirmwareLinkDependencies` heapsorts and compacts those references
into unique consumer-to-provider ordering facts by firmware-node identity. A
board composition maps those node identities to DeviceKit registry
identifiers and supplies the resulting `DevicePowerDependency` list; the
decoder deliberately does not invent that registry mapping or treat a clock
index, reset index or supply name as a power edge of its own.

`deviceTreePowerDomainIdleStates` reads the power-domain binding's low-power
state namespace. State nodes are exact leaf children of `domain-idle-states`
containers: their required node-name prefix, exact `domain-idle-state`
compatible string, entry/exit latency and minimum-residency cells, optional
PSCI parameter and optional descriptive name are validated under the
binding's closed property vocabulary. A power-domain provider's
`domain-idle-states` phandles resolve forward against the complete
handle-sorted state table, while references from nodes without
`#power-domain-cells` or references to unknown, invalid or disabled states
are malformed. Rows preserve provider and target immutable node identity,
phandles, the provider's exact domain specifier width, property ordinal and
reference-cell offset in caller-pinned storage. Semantic validation finishes
before reference output is written; choosing a domain idle state or issuing
its controller operation remains machine composition (PW-188). The tests
cover exact forward evidence, the closed state shape, disabled endpoints,
failure atomicity and 64/1,024-reference scaling.

`deviceTreePowerDomainPerformance` reads the power-domain binding's performance
and hierarchy associations. Every phandle-carrying `operating-points-v2` table
is reported once in handle-sorted fixed storage; enabled power-domain providers
then resolve their own `operating-points-v2` phandles against enabled table
identities while preserving provider/table node identity, property ordinal and
immutable reference-cell position. A zero-cell provider is the binding's single
power domain and must name exactly one table. A multi-domain provider may name
one shared table or several implementation-specific tables, so the generic
reader preserves every entry without inventing a domain-index mapping.
`power-domains-child-ids` is decoded only for enabled multi-cell providers and
must have exactly as many cells as that provider's parent `power-domains`
references decoded by `deviceTreePowerDomains`; each row keeps the opaque child
identifier beside the reference ordinal, and the property is malformed on an
enabled non-provider. Disabled providers retain malformed
cell-shape rejection but do not validate endpoints they cannot use. No row
programs a power-domain controller or selects an operating point (PW-224).

`deviceTreeAssignedClocks` reads the separate boot-time clock configuration
namespace over the validated clock providers of the same tree. Each
`assigned-clocks` tuple resolves through its provider's `#clock-cells` width;
parallel `assigned-clock-parents` tuples have exactly one entry per assigned
clock, with a single zero cell preserved as the binding's explicit
no-reparenting marker, and parallel `assigned-clock-rates` cells preserve
zero as no rate change. Rows are in tree and tuple order in caller-pinned
fixed storage. Validation and counting complete before the first output byte
is written, disabled consumers produce no rows, malformed references,
duplicate properties or cardinality mismatches fail the whole read, and the
decoder only reports firmware's requested initial parent/rate facts — it
never reparents or programs a clock controller itself (PW-173). The tests
check exact endpoint widths, zero markers, failure atomicity and 64/4,096-row
scaling.

`deviceTreeBasicClocks` adds the rate semantics of the two clock-provider
bindings whose rates are completely described in firmware. A `fixed-clock`
row requires `#clock-cells` zero and `clock-frequency`, preserves optional
accuracy and output-name evidence, and rejects parent or factor properties.
A `fixed-factor-clock` row requires exactly one enabled non-self parent tuple,
multiplier and nonzero divider, preserves the parent's variable-width
specifier in immutable tree memory and exposes exact truncating full-width
rate arithmetic without wrapping overflow into a false frequency. Validation
and counting complete before rows are published; disabled providers remain
inert evidence (PW-206). `deviceTreeResolveBasicClockRates` is the shared
allocation-free resolver over those rows: it heapsorts handle lookup evidence,
walks each functional fixed-factor chain once in reverse topological effect,
preserves row order in its answers, propagates exact frequencies downstream,
and fails chains closed as cyclic, disabled, externally parented or
unrepresentable rather than wrapping or inventing a parent rate. Clock-controller
ownership, resolution of a parent outside the basic-clock family and actuation
stay in machine composition (PW-207). The tests cover exact rates, chain order,
external/disabled/cyclic answers, overflow propagation, nonzero-width parent
specifiers, malformed shapes, failure atomicity and 64/1,024-row scaling.

`deviceTreeGPIOControlledClocks` decodes the simple GPIO-controlled provider
bindings. A `gpio-gate-clock` requires `enable-gpios` and preserves its absent
or single optional parent distinctly; a `gpio-mux-clock` requires exactly two
parents and `select-gpios`. Both require `#clock-cells` zero, resolve every
variable-width parent tuple through the validated clock-provider table, resolve
the control GPIO through an enabled controller and preserve the immutable GPIO
specifier so controller-specific leading cells and the final polarity flags
stay exact. The closed binding vocabularies reject invented output names or
other additional properties. GPIO actuation, parent-rate selection, clock
registration and cache lifetime remain machine composition (PW-208). The tests
cover exact gate/mux evidence, variable-width specifiers, disabled rows,
missing/unknown endpoints, malformed shapes, failure atomicity and
64/1,024-row scaling.

`deviceTreeOperatingPointDependencies` reads the OPP namespace's other power
relationship: the `required-opps` links inside operating-point nodes. It
preserves every point's immutable table/node identity, phandle, exact
`opp-hz` entry bytes bounded to the binding's 32 clock entries (PW-215),
optional `opp-level`, exact flattened `opp-microvolt`, `opp-microamp` and
`opp-microwatt` supply cells (PW-218), exact `opp-supported-hw`
subgroups and exact `opp-peak-kBps` / `opp-avg-kBps` interconnect
bandwidth arrays. Frequency, level or peak bandwidth is the point's
performance identity; average bandwidth without peak, mismatched bandwidth
cardinalities and overlong arrays are malformed (PW-192). Voltage grouping
is resolved only after composition supplies the regulator count: one cell
per supply is a fixed target and three cells per supply are target,
minimum and maximum in supply order. Ambiguous cardinalities, zero selected
voltages and inverted ranges return nil rather than a regulator request,
while zero current and power entries remain the binding's explicit
not-required markers. Named `opp-microvolt-<name>`, `opp-microamp-<name>` and
`opp-microwatt-<name>` properties are preserved in the same caller-pinned
immutable form and use the same per-point selection rule: a matching suffix
wins for that electrical kind, otherwise the point's unnamed property is the
fallback. Missing named-row capacity fails the decode rather than silently
dropping the machine's electrical variant evidence (PW-220).
`clock-latency-ns`, `turbo-mode` and `opp-suspend`
remain exact transition evidence, and each row carries its table's
`opp-shared` coordination evidence. The booleans are presence-only and a
valued or repeated form is malformed (PW-219). Hardware
filtering implements the binding's subgroup semantics directly: a subgroup
matches only when every hierarchy level shares a nonzero bit with the
machine mask, any matching subgroup enables the point, and unrestricted
points match (PW-193). The same complete flattened cardinality applies here:
32 subgroups of at most four levels are 128 cells; a hierarchy deeper
than four or a grouping with more than 32 subgroups is outside the binding
(PW-214). The decoder then reports each dependency
with source and target identity, target phandle, property ordinal and
immutable reference-cell offset. Forward references resolve because the
whole point namespace is collected and handle-sorted before validation;
duplicate nonzero phandles, unknown or disabled targets, a target in the
source's own table and two targets of one table in one property are
malformed. Disabled source points remain visible in the point table but
produce no dependency rows and do not validate targets they cannot use.
Validation uses a caller-pinned scratch dependency table before the final
fixed output is written, so a malformed graph never publishes output rows;
the decoder still chooses no voltage, frequency or power-domain programming
order itself (PW-187). The tests cover exact source/target evidence,
forward references, named-electrical selection and capacity, failure
atomicity, disabled endpoints, malformed shapes and 64/1,024-edge scaling.

`deviceTreeRegulatorConstraints` reads the operating envelope of the same
regulator namespace in two allocation-free linear passes: the first validates
and counts the whole table before any output write, the second writes it.
Records are in tree order and use the same immutable node-name identities as
the supply-link provider records. It preserves `regulator-name` by immutable
tree position, validates voltage and current minima/maxima, offset,
input-current limit, uncaptured system load, power budget, maximum safe
voltage step, active-discharge choice, ramp and settling times, initial
and allowed modes, and the exact always-on/boot-on/bypass/set-load,
soft-start, pull-down, system-critical and over-current flags. The same row
carries the binding's exact over-current, over-voltage, under-voltage and
temperature protection/error/warning cells and the under-voltage
less-critical window, preserving zero as an explicit disable and one as
enable-without-a-numeric-limit rather than treating either as absence. A
malformed or repeated known fact or an inverted range fails the whole table;
unknown `regulator-` properties keep the node in the namespace without
becoming kernel facts, so newer binding fields cannot silently alter power
policy. The decoder reports the facts only: a composition or regulator driver
still decides which requests are legal for the actual controller.

`deviceTreeRegulatorSuspendStates` decodes the `regulator-state-standby`,
`regulator-state-mem` and `regulator-state-disk` children of regulator nodes
in the same atomic two-pass style. It validates the closed property set,
duplicate states and properties, on/off contradiction and voltage ranges,
and preserves the deprecated explicit suspend voltage separately from the
minimum rather than silently substituting one for the other.
`deviceTreeRegulatorCouplings` decodes coupling references into directed,
handle-sorted fixed rows. Following the regulator core's parity rule, an
enabled reference must resolve to an enabled regulator that links back, both
sides must carry the same number of coupled regulators, and their matching
positive spread cells must agree. Graph validation happens in caller-pinned
sorted scratch before the first output byte is written. Supply ordering
remains the separate supply-link surface: whether a coupling is also a
prohibited supplier relationship is decided by joining the two exact firmware
graphs, not by embedding supply decoding in coupling rows.

`deviceTreeWakeSources` reads the standard `wakeup-source` boolean in the
same atomic two-pass style (PW-174). Rows are exact node identity, phandle
and enabled-bit evidence in tree order; disabled nodes remain visible rather
than being confused with absent capability. The decoder validates the empty
boolean shape and duplication but does not infer which interrupt or network
filter the device uses. A board composition joins that evidence with
DeviceKit's device and interrupt inventory before
`WakeSourceRegistry.registerDeviceSource` can arm the source. On ACPI machines
`acpiDeviceWakeResources` is the corresponding exact `_PRW`/`_S0W` reader
(PW-175): it preserves fixed or GPE-block-device event forms, the deepest
system sleep state, ordered power-resource references and the supplementary
S0 device-state bound in fixed output after whole-namespace validation. The
same ACPI boot pass can use `acpiDevicePowerResources` for `_PR0`…`_PR3`:
exact D-state resource lists, empty packages and firmware order are retained
so the power plane can order the rails a transition must keep or release
(PW-176). `acpiDevicePowerSupportResources` completes that topology with
`_PRE` enumeration rails and the one validated `_PRR` reset resource, whose
target must carry a zero-argument `_RST` method object (PW-183).
`acpiDevicePowerStateEvidence` separately preserves the integer power-state
constraints `_S1D`…`_S4D`, `_S0W`…`_S4W`, presence-only `_IRC` and `_DSC`,
including the required wake-depth ordering and the `_DSC` support/D3cold
rules, without choosing ACPI's policy result for the machine (PW-184).
Runtime transition control remains a serialized composition operation. The
ACPI invokers validate `_PSC`, `_PS0`…`_PS3`, `_PSE`,
`_DSW`/`_PSW`, power-resource `_STA`/`_ON`/`_OFF` and reset `_RST` at the
firmware boundary (PW-179), but they deliberately do not infer that shared
rails or dependent devices changed merely because one method completed.
`AcpiPowerTopology` indexes the decoded `_PRn` rows and unique power
resources in caller-pinned direct-index storage; `acpiPlanPowerTransition`
then turns a complete serialized current/target device-state batch into the
exact ordered `_ON`, `_PSn` and `_OFF` effects (PW-185). It preserves
firmware list order for power-up, reverse order for release, shares each
physical rail once even when firmware duplicates a reference, keeps a rail
on until the last current user leaves it, retains enumeration/wake/reset
holds, models D3cold as D3hot plus power removal, and keeps a target-hot
entry rail powered across every device method that needs it rather than
cycling it once per device. The planner invokes no AML and chooses no
policy state: the machine composition supplies the ordered batch, executes
the operations through the runtime invokers and commits its accounting only
as effects complete. Root
`_S0`…`_S5` sleep-type evidence, `_TTS`, `_PTS`, `_WAK` and scoped `_SWS`
are available for the board's sleep/shutdown primitive (PW-180); the final
PM1 or hardware-reduced register write stays outside this generic package.
The transition-plan tests cover shared-rail retention, cold-entry ordering,
external holds, unchanged occupants, contradictory input, duplicate rows and
64/1,024-device planning cost.

`deviceTreePowerSupplies` reads the devicetree power-supply binding in the
same atomic style (PW-279, PW-280): battery rows preserve every
`simple-battery` design and charging fact as the exact optional one-cell
value firmware published, plus the exact chemistry vocabulary, ordered signed
operating, ambient and alert Celsius ranges, resistance-temperature pairs,
open-circuit-voltage Celsius selector and voltage-drop correction evidence.
Open-circuit-voltage capacity tables are validated as whole voltage/percent
pair tables and published keyed by their exact carrying node; when the
Celsius selector exists it must densely select table zero through the last
table, because entry N is exactly table N's temperature. Each battery row
carries the head and count of its exact same-node table chain, so lookup
follows that battery's tables rather than scanning the machine-wide rows.
The lookup surface implements the binding's arithmetic exactly:
nearest-Celsius table selection with firmware-order ties, strictly descending
voltage and resistance-temperature tables, endpoint clamping and
full-cell-range integer linear interpolation truncated toward zero. Unsorted
or duplicate-coordinate tables produce no estimate rather than a fabricated
state of charge or resistance. Voltage-drop evidence is likewise exact:
`volt-drop-thresh-microvolt` may not exceed the binding's 48-volt limit, the
basis-point capacity and signed millicelsius arrays remain immutable tree
cells, and every exact single-digit `volt-drop-N-microvolt` table is chained
to its carrying node. On a battery a published table must have the same
entry count as `volt-drop-soc-bp` and its index must select an existing
temperature entry; sparse indices remain valid because only entry N gives
table N its temperature. `voltageDropTable(atTableIndex:)` follows only the
battery's chain and validates those associations, deliberately without
inventing charger-vendor correction arithmetic the binding does not define.
`monitored-battery` references resolve against the complete phandle
population after one cold-boot heap sort of the caller-pinned handle scratch,
so a charger or fuel gauge naming nothing, a non-battery or a disabled
battery is malformed firmware rather than a silently dropped wire. Each
`power-supplies` reference is a flat supplier-topology row in exact cell
order, resolved by the same sorted population to an enabled phandled node;
unknown or disabled suppliers are malformed wiring evidence. Topology rows
preserve the consumer-to-supplier meaning, firmware order and duplicates
without inferring device types, runtime online state or graph policy. Every
reference resolution is logarithmic rather than a scan of unrelated machine
nodes. Unit conversion, live charge/rate and temperature measurement,
deciding when terminal voltage is open-circuit evidence, applying resistance
or voltage-drop compensation, supply-driver ownership and which facts the
power page publishes remain machine composition, as they are on the ACPI
smart-battery surface.

Devicetree terminal platform primitives are exact fixed evidence rather than
last-minute property parsing. `deviceTreeSystemPowerMethods` validates
`syscon-poweroff`/`syscon-reboot` provider structure and masked little-endian
write shape (PW-200); `deviceTreeGPIOPowerOffMethods` and
`deviceTreeGPIORestartMethods` validate singular variable-width GPIO
specifiers, polarity, initial-line ownership, timing and handler priority for
GPIO-controlled boards (PW-201, PW-203). `SystemPowerRegisterWrite` performs
only a prevalidated syscon write through composition-owned accessors, while
`SystemPowerGPIOPulse` supplies the shared active/inactive/active/wait step
program. GPIO restart keeps its binding's distinct `open-source`,
non-suffixed delay properties and priority-129 default instead of borrowing
power-off evidence; a completed wait means the CPU survived and the machine
may fall through to lower-priority restart handlers. `deviceTreeRestartChain`
joins the enabled syscon and GPIO restart rows into one fixed priority-ordered
chain with deterministic tie evidence, filtering power-off and disabled rows
before publication and sorting in caller-pinned storage (PW-204).
`deviceTreePowerOffChain` is the matching terminal-off projection: enabled
`syscon-poweroff` rows carry the handler family's normal priority of zero
because their binding has no priority property, GPIO rows use their exact
binding-resolved priority, restart and disabled rows never enter the chain,
and equal priorities use only a deterministic syscon-before-GPIO ordering
rather than invented firmware preference (PW-205). Controller lookup, aperture
mapping, physical line actuation, serialized hardware access, handler
sufficiency and the shutdown/restart point of no return remain machine
composition.

`DeviceSleepDriver` asks the manager to suspend or resume one node and waits
for the answer. A board's `SuspendPlatform` forwards `suspendDevice` and
`resumeDevice` to `suspend(node:reason:link:)` and `resume(node:reason:link:)`;
`DeviceManagerLink` is the composition's path to the manager (post a request,
wait for the next answer until a Boot-clock deadline, report a request nobody
answered). `DeviceSleepBudget` holds the board's two waits: all devices'
suspension together, and one wait on a resume. A suspend that is not answered
in time is withdrawn and fails the transition; a device that does not answer
the withdrawal either is `lost` and is skipped until `reinstate(node:)`.
`times` holds how long the device phases took, for the 300 ms bound of
DeviceKit.md section 16.3.

`WakeSourceRegistry.registerDeviceSource` registers an interrupt or network
pattern only for a registry device marked wake-capable (§26.2).

### Packets that match a wake pattern

A network device that matches patterns in hardware raises its wake interrupt.
For one that cannot, the kernel matches what the device receives while the
machine sleeps (§26.2, PW-105, PW-106). `WakeSourceRegistry` takes a third
piece of pinned storage, `deviceBuckets`, and chains each device's network
patterns under it; `matchPacket(device:token:count:byteAt:)` (or
`rawPacket:`) returns the wake of the newest pattern of that device that is
armed for the sleep `token` and matches, reading that device's chain only.
`armedPatternCount(device:token:)` says whether the device has anything to
match for the sleep.

The device's receive path holds one pinned `PacketWakeWatch`. The sleep path
calls `open(token:)` once the patterns are armed and `close(token:)` when
they are disarmed. The receive path calls
`received(gate:kick:match:)` for every packet; `match` is handed the sleep's
token and calls `matchPacket` under the lock that serializes the registry.
With the watch closed that is one atomic load. A match signals the gate with
cause `networkPattern`; the packet is delivered to the stack either way.

`tests/TarwinPowerTests/PacketWake.swift` holds the behavior and measures a
match with 16 and with 4,096 devices holding patterns (about 0.25 ns per
packet apiece in a debug build on the development machine).

The network worker is that receive path (PW-108). The nested package
`net-wake` (product `TarwinPowerNetWake`) adds two calls to tarwin-net's
`NetWorker`, both made on the network task. `beginPacketWake(sleep:watch:gate:kick:match:woke:)`
is the arming of a kernel-matched device's patterns: it attaches the watch
to the worker's ingress packet-filter site and opens it for the sleep, or
refuses with nothing changed (no room on the worker, or the watch open for
another sleep), in which case the patterns are not armed. `match` answers
`matchPacket` for the device under the registry's lock; `woke` hears the one
packet wake of the sleep. `endPacketWake(sleep:watch:)` is the disarming. A
running interface has no handler. The tap sits behind the filters the
interface already has, so a packet one of them drops or redirects wakes
nothing; it reads the unit the driver delivered, so a pattern's offset counts
from that unit's first byte; and it always passes the packet on.

The registry's sleep arming is once per registration while the tap is once
per device, so the composition pins one `PacketWakeDeviceBinding` beside each
kernel-matched device's worker and watch (PW-140). Its `arm` attaches the tap
for the device's first armed network pattern of the sleep and shares it with
the others; its `disarm` closes the tap only with the last one. Arming
rollback therefore cannot remove the tap from underneath another pattern of
the same sleep, resume disarms exactly what was armed, and an untap failure
leaves the last registration marked for the recovery path to retry.

`PacketWakeBindingSet` is the fixed multi-device dispatch table a composition
uses in those registry callbacks (PW-142). Boot pins the worker, watch and
binding of each kernel-matched device and adds them to caller-pinned slots
and power-of-two device hash buckets. `handles` tells the callback whether
the source belongs to the table, `arm` and `disarm` invoke the device's own
binding, and lookup follows only that device's hash chain rather than every
interface or empty capacity. Hardware-matching network devices and every
non-network source keep their board operations beside this table. A device
cannot be removed while a sleep still needs its tap. The set's
`armForSleep` and `disarmForSleep` run the registry's whole arming and
resume dispatch (PW-143): table-owned network patterns go through their
device bindings while interrupts, wake timers, hardware-matching network
devices and unbound patterns go to the board operations the composition
supplies, with rollback using the same routing.

`kernel-net-wake` (product `TarwinPowerKernelNetWake`) is the composition
boundary that puts that dispatcher into a kernel (PW-146). A pinned
`KernelPacketWakeDispatcher` joins one pinned `KernelWakeSourceSpace` with one
pinned `PacketWakeBindingSet`. Its arming entry uses the space's serialized
`armForSleep(token:through:)` borrow, so the registry and rollback scratch are
the kernel space's own pinned storage rather than copies, and supplies the
packet-match closure itself: the worker tap names the device and the closure
enters `withRegistry` to run `matchPacket` under the wake-source lock. Resume
routing likewise enters `withRegistry` and uses the binding table's exact
armed-list disarm routing. Hardware wake, timers and unbound or
hardware-matching network devices still belong to the board operations the
composition passes to the dispatcher.

In `net-wake/`, `swift test --filter TarwinPowerNetWakeTests` delivers
datagrams to a real worker beside a real registry, gate and watch: a match
wakes once with its attribution and still reaches the rest of the chain, a
miss, a short packet, another device's pattern and a filtered packet do not
wake, an earlier wake is kept, refusals leave nothing behind, several
patterns of one device share one tap across arming, rollback and resume, and
patterns of several devices dispatch through one table to the right worker
and binding, including rollback, removal refusal and unknown-device refusal.
The registry dispatch test proves table and board sources reach their own
operations in one armed cycle and are disarmed through the same routes.
A tapped packet is measured with 16 and 4,096 devices holding patterns, and
table lookup at 16 and 4,096 registered devices. No network driver registers
with `wakeOnPattern` set yet; the kernel dispatcher exists in
`kernel-net-wake`, but no machine composition pins one in its sleep path yet.

In `kernel-net-wake/`, `swift test --filter DispatcherTests` places the
dispatcher beside a real worker, gate, pinned kernel wake-source space and
binding table. The tests prove that board and worker-tap sources are armed
through one serialized kernel pass, that the dispatcher's own retained match
closure enters the space's registry serialization and attributes exactly the
matching port wake, that rollback uses the space's pinned scratch to remove
shared taps, and that disabled registrations never reach either route.

Every request touches one slot. `tests/TarwinPowerDevicesTests` measures a
suspend and resume on planes of 64 and 4,096 devices and plane construction
on 256 and 4,096. Run `SWIFTC=swiftc sh check-devices-profile.sh` for the
non-allocating three-ISA object check.

### Kernel log (§28.1)

The nested package `log` (product `TarwinPowerLog`) puts the power and
thermal paths on the kernel log; it depends on `tarwin-trace`, so it sits
at layer 5 and `tarwin-power` stays at layer 4 (PW-071). Make a
`PowerLogEvent` from the value the path already has (the `PowerStateEvent`
of a state change, `SleepRefusal(admission)` for a sleep that was not
admitted, `WakeLockEnd(state)` for a lock that expired or was revoked, the
exit of a shutdown, a device nobody answered for, a refused actuator) and
call `log.report(event, cpu:at:)`. The event carries its category (`power`
or `thermal`) and its level; for an event the log list does not record,
neither the clock nor the text is evaluated (PW-069). The thermal poll keeps
one `ThermalLogState` and calls `log.report(evaluation, since:&state, …)`,
which logs only when the thermal state in force or the completeness of its
input changed (PW-070). In `log/`, run `swift test --filter TarwinPowerLogTests` (the
tests read the entries back through the logger service's ring view, drive
the sites from the real state machine and zone registry, and measure an
entry on 64- and 65,536-record logs and a disabled one) and
`SWIFTC=swiftc sh check-profile.sh` for the non-allocating three-ISA
object check.

The nested package `kernel-log` (product `TarwinPowerKernelLog`) is the
composition-facing join between the kernel power paths and that log (PW-131).
The service-visible sleep and frequency outcomes it reports live in
`TarwinPower`, so the join does not depend on the whole call-kernel stack.
Pin one `PowerTransitionObservation` beside the composition's sleep
and shutdown controllers: its `reportSleepAdmitted`, `reportSleepFinished`,
`reportLeaveStandby` and `reportShutdownAccepted` methods are the machine
requirements' exact state-machine points. They write the state change to the
kernel log and return the same `PowerStateEvent` for the power trace ring,
with sleep follow-ups preserved for the composition to run after the power
locks are released. Pin one `PowerThermalObservation` beside the thermal
space and call `reportEvaluation` from the thermal space's
`powerThermalEvaluationApplied` machine hook. That hook runs only after the
evaluation is in force, machine-wide enforcement has completed and the
PowerInfo and pressure publications are installed, while the thermal lock is
still held, so the log cannot reorder against or precede the transition it
describes (PW-152). The same package's `KernelLog` extensions report
service-call outcomes that have no transition hook and lifecycle endings the
power space observes: refused
sleep admission, degraded recovery, unaccepted shutdown results, expired or
revoked wake locks, and effective frequency-ceiling programming. The kernel
power space reports each terminal wake-lock end through its
`powerWakeLockEnded` machine hook before publishing the object-state change,
so the composition's log and object lifecycle cannot diverge. A composition
whose DeviceKit manager link is wrapped in `DeviceSleepLogLink` reports a
device-power request that passes its deadline to the power log and then to
the manager supervisor in the same serialized `unanswered` invocation. Its
`DeviceSleepLogClock` supplies the Monotonic timestamp (distinct from the
link's Boot-time deadlines), and that clock is not read at all when the
entry's category and level are filtered.
Run `swift test --filter TarwinPowerKernelLogTests` in `kernel-log/` and
`SWIFTC=swiftc sh check-profile.sh` there for the non-allocating three-ISA
object check.

### In the kernel (§26.2)

The nested package `power-kernel` (product `TarwinPowerKernel`) is what a
kernel links to run the power calls (PW-080 to PW-085). Pin a
`KernelPowerState` (the `WakeLocks` table and the `WakeAlarms`), the object
slabs and the power page, make one `KernelPowerSpace`, and register

    PowerCalls(context: KernelPowerContext(calls: calls, space: power))

for call numbers 86, 87 and 134. The kernel's `CallMachine` conforms to
`PowerCallMachine` and routes a `WakeLock` from `destroy`,
`lastHandleClosed` and `objectInfo` to the space's `destroy`,
`lastHandleClosed` and `info`; it calls `settle` after a call that closed
handles, `reclaim` from a tick while `retiredCount` is nonzero, `service`
from the timer it programs for `powerDeadlineChanged`, and `cancelWake` for
a cancelled port operation that `ownsWake` recognizes. Suspend admission
and the power service read through `withState`; thermal or battery policy
revokes with `revoke`. In `power-kernel/`, run
`swift test --filter TarwinPowerKernelTests` (the calls run through the
real providers, handle tables and completion ports on host threads, and a
benchmark holds acquire + close, admission and schedule + wake level from
16 to 4,096 standing locks and alarms) and `SWIFTC=swiftc sh
check-embedded.sh` for the non-allocating three-ISA build.

The power space's service deadline and the thermal space's poll deadline are
Boot-clock sources of the kernel's deep per-CPU timer lanes (PW-153). Boot
makes one `KernelPowerDeadlineRouter` beside each lane (PW-154): it owns the
distinct service and thermal registrations, and the machine's
`powerDeadlineChanged` and `powerThermalPollDeadlineChanged` hooks call its
matching publication methods with the exact announced instant, lane clock and
comparator hardware. The lane's center root, not the power owner alone,
decides the one comparator program, so scheduler, timer-object, accounting,
power and thermal deadlines share it in deadline order. Inside a split
comparator interrupt the interrupt owner passes the begin pass's due center
root to `drainComparatorDeadline` with the pinned power and thermal spaces.
The router drains only the implicated owner: service expires wake locks and
delivers a bounded batch of wakes, while thermal polls a bounded batch of
firmware sensors, evaluates, enforces and publishes. Deadline hooks raised
synchronously by that drain only republish; the lane's finish pass performs
the single post-drain comparator write. `UInt64.max` withdraws a source,
while a wrong-owner root drains nothing and a wrong-domain or reused key
fails closed without touching hardware.
`swift test --filter PowerDeepTimerCompositionTests` runs the sharing,
routing, split-interrupt, refusal and full-center scale behaviour.

The power service reaches the same space through its `Power` resource
(§9.4): bank `0x10900` of the private call index (PW-110). Register

    PowerServiceCalls(
      context: KernelPowerServiceContext(
        calls: calls, space: power, thermal: thermal, policy: policy,
        wakeSources: wakeSources, energy: energy, resources: resources))

for `TarwinCall.powerWakeLocks`, `TarwinCall.powerRevokeWakeLock` and the
thermal, polling, frequency-ceiling, wake-source and energy calls of the
banks at `0x10910` to `0x10950` below.
`Power.wakeLocks(power, version, cursor, address, bytes)` writes the locks
holding power, oldest first, as 112-byte version-1 records (identifier,
process, kind, scope, device, deadline, reason), at most 16 a call, and
answers the count and the cursor of the next page (zero at the end; a
cursor whose lock stopped holding power is `BadState` and the reader
starts again, PW-109). `Power.revokeWakeLock(power, lock)` revokes the lock
a record names. Only a handle to the registered `Power` resource carrying
`Inspect` is accepted. `swift test --filter PowerServiceCallTests` runs
both through the real handle tables and resource directory, and its
benchmark holds a page read from the middle of the list and a revocation
level from 32 to 4,096 locks holding power.

The thermal calls (§26.4, bank `0x10910`, PW-111) are over
`KernelThermalSpace`, the kernel's owner of the `ThermalZones` table, the
firmware `ThermalPoll`, the thermal state in force and the pinned
`ThermalPropagationTable` of compact frequency clusters. The kernel makes
one at boot from pinned storage and the machine's `MachineForm`; boot
registers the table zones and their periods through `registerFirmwareZone`,
registers each frequency cluster and its board-certified limits in the
propagation table, and programs the thermal timer from
`powerThermalPollDeadlineChanged` exactly as the space announces it: the
registration of a zone, the removal of one, the exit of a poll owner and
every serviced batch announce the earliest due instant under the same
thermal lock hold whenever it moves, and `UInt64.max` disarms the timer
when no poll entry remains (PW-141). The timer's fire calls
`pollFirmwareAndApply(now:limit:machine:)`. That pass reads due sensors
through the machine's bounded `powerReadThermalSensor`, evaluates even when
nothing was due so aged input cannot remain fresh, stores the answer as the
state in force, and propagates it as one machine-wide round before returning
the next deadline. In the first phase the machine's
`powerThermalProgramFrequency` refreshes every serialized cluster governor
without installing class enforcement; in the second, after all frequency
programming is complete, `powerThermalFrequencyKept` supplies positive
enforcement evidence and `powerThermalEnforce` installs the propagated class
caps and placement answer. Missing evidence escalates only the internal
enforcement band, never the measured state processes read; later hardware
evidence enters through `refreshFrequencyEvidence`, which recomputes only
that cluster's committed application and never invents a new thermal state.
`processExited(_:)` removes the zones, poll entries and pressure
subscriptions of a process that exited.

When the composition pins a `KernelPowerPage` with the space, the same
serialized evaluation asks the machine-facing composition for the
machine-wide CPU throttle after enforcement and revises that page before
the pressure fan-out. `powerThermalCPUThrottle` borrows the completed
propagation table so the composition can weigh clusters by topology; an
out-of-range answer is clamped to the ABI's fail-closed 100 percent, while
a missing or stale service baseline makes the revision publish nothing
without weakening enforcement. When the composition pins a
`ThermalPressureBroadcaster` with the space, the same serialized evaluation
then publishes the visible band to that fan-out. Once state, enforcement and
both publications are complete, `powerThermalEvaluationApplied` is the
composition's exact serialized observation point for kernel-log deduplication
and trace evidence; in a firmware poll it runs before the next deadline is
announced or the thermal lock is released (PW-152). Registration and
unregistration go through `registerThermalPressureSubscriber` and
`unregisterThermalPressureSubscriber`; publication only links subscribers
into the pending ring. `drainThermalPressure(limit:send:)` runs outside the
thermal lock under the broadcaster's own leaf lock, offers the newest state
to a bounded batch, retries backpressured channels without starving others,
retires gone channels immediately, and coalesces superseded transitions.

- `Power.registerThermalZone(power, role, fair, serious, critical,
  staleAfter)`: a sensor driver's zone, owned by the calling process. Role
  0 is a platform zone, 1 a skin zone; the thresholds are millidegrees
  Celsius, strictly rising; the window is how long a sample counts, in
  nanoseconds. Answers the zone.
- `Power.recordThermalSample(power, zone, millidegrees)`: one sample,
  taken as read at the kernel's Boot clock.
- `Power.removeThermalZone(power, zone)`.
- `Power.thermalState(power)`: the state in force (`ThermalStateWord`: the
  state, whether every applicable zone had a fresh sample, how many had
  none, how many apply) and the Boot time of the evaluation that set it.
  It is a stored answer: a sample changes it at the kernel's next poll.

The service-facing PowerInfo page is revised, never reconstructed by the
thermal producer. After the power service has published the baseline power
sample, `PowerPageWriter.publishThermalEvaluation` writes the evaluation's
fail-closed visible band and the machine-wide CPU throttle chosen by the
composition while preserving the battery, supply, low-power-mode, time,
power-draw and GPU fields already present. An incomplete evaluation is
Critical to processes just as it is to the cluster governors. The revision
fails before a baseline publication rather than inventing power-service
facts, refuses a throttle outside the ABI range or a regressing Boot time,
changes nothing in either case and notifies only after a coherent page is
visible to readers.

`swift test --filter PowerThermalCallTests` runs them through the real
handle tables and resource directory; its propagation cases prove the
machine-wide frequency-before-enforcement order, exact post-enforcement
observation and the positive-evidence
escalation, and its fan-out cases prove newest-state pressure delivery,
coalescing, backpressure retry, exact owner teardown and unregistration;
its PowerInfo case proves that the enforced revision preserves the service's
battery, supply, time, draw and GPU fields. Its benchmarks hold a sample,
a state read, a registration with its removal, evaluation/application and
the firmware-poll kernel path level from 16 to 4,096 zones. `power-kernel`
composes the space with a pinned propagation table, optional pressure
broadcaster and optional power page; no platform kernel composition feeds
it a `Thermal` driver yet.

The polling calls (§10.5 rule 2, bank `0x10920`, PW-112) are over
`KernelPowerPolicySpace`, the kernel's owner of the `Power` resource's
policy. The composition pins one `KernelPowerPolicyState` holding the
`PowerResourcePolicy` (one polling-allowance slot per CPU, a power-of-two
bucket count at least that) and makes the space over it; its transition
machinery admits and finishes sleep and shutdown cycles through
`withPolicy`, the grant path of the polling CPUs consults the policy
there, `processExited` is called for every process that exits and
`cpuOffline` for every CPU that goes offline. Its machine answers
`powerSystemService` (whether a process is a live system service) and
effectuates the grants: `powerPollingGranted` is `grantRingPolling` and
`powerPollingRevoked` the directory's revocation, both under the
power-policy lock, the polling directory's lock inside it.

- `Power.allowPolling(power, process, cpu)`: allow the system service
  `process` a dedicated polling CPU. A repeated grant of the same pair
  succeeds unchanged; a process that is not a system service is
  `AccessDenied`, a CPU already allowed is `Busy` with the holder in the
  detail, a process holding another CPU is `BadState` with that CPU in the
  detail (one process polls on one CPU), and process zero or a CPU the
  machine does not have is `InvalidArgument`.
- `Power.withdrawPolling(power, process)`: end the allowance; `NotFound`
  when the process holds none.

`swift test --filter PowerPollingCallTests` runs both through the real
handle tables and resource directory, the withdrawal-on-exit and
CPU-offline paths and the consult the polling grant makes of the policy;
its benchmark holds a grant and a withdrawal level from 16 to 4,096 CPUs.

The frequency-ceiling call (§9.4, bank `0x10930`, PW-113) is the CPU
power-policy operation of the same policy space:

- `Power.setFrequencyCeiling(power, cluster, hertz)`: set one frequency
  cluster's policy ceiling, or clear it when `hertz` is zero. A nonzero
  ceiling is a maximum rather than necessarily a control point: the
  machine applies the greatest certified control point not above it. The
  ceiling can lower what the thermal band allows, never raise it. An
  unknown cluster or one below every control point is `InvalidArgument`;
  an actuator refusal is `BadState` and leaves that governor fail-closed
  until a later programming succeeds.

The composition implements `powerFrequencyCeiling` because only it knows
where a cluster's `ClusterGovernor` lives, how that governor is serialized
with dispatch and how the actuator is programmed. It finds the cluster and
calls the application closure once under the power-policy lock; the closure
runs `PowerResourcePolicy.setFrequencyCeiling` with the authority the call
proved. `swift test --filter PowerFrequencyCallTests` runs the call through
the real handle tables, resource directory and governors, including
rounding to a control point, thermal's upper bound, fail-closed actuator
refusal and recovery; its benchmark holds a change level from 16 to 4,096
clusters.

The wake-source calls (§26.2, DeviceKit.md section 16.4, bank `0x10940`,
PW-114) are over `KernelWakeSourceSpace`, the kernel's owner of the pinned
`WakeSourceRegistry` together with its pinned rollback scratch. The
composition makes one at boot, arms and disarms the registry for a sleep
through `armForSleep` and `disarmForSleep` with its bounded per-source board
operations, activates interrupt sources and matches network packets under the
same serialization, and calls `processExited` for every process that exits.
When a fixed routing table such as `PacketWakeBindingSet` owns part of the
sleep dispatch, `armForSleep(token:through:)` lends that composition the
registry and its pinned rollback scratch under the same lock for exactly one
whole-registry arming pass (PW-145); resume dispatch borrows the registry
through `withRegistry`, whose lock is the serialization the binding table
already requires. The service calls are:

- `Power.wakeSources(power, version, cursor, address, bytes)`: one page of
  registrations, oldest first, as 48-byte version-1 records (source, owner,
  device, kind, owner-enabled and service-selected flags, pattern offset and
  byte count). Cursor zero starts the list; a cursor whose registration is
  gone is `BadState` and the reader starts again.
- `Power.registerWakeSource(power, owner, device, kind, patternAddress)`:
  register a driver's declaration, attributed to `owner`. Kind 0 is an
  interrupt, 1 a timer, 2 a network pattern. A network pattern is a fixed
  288-byte version-1 record (offset, byte count, 128 data bytes, 128 mask
  bytes); `patternAddress` is zero for the other kinds. The machine's
  `powerRegisterWakeSource` proves the owner/device pair against DeviceKit's
  wake-capable devices and the process table, and invokes the registration
  closure inside the composition serialization that makes a concurrent
  process exit either refuse the declaration or tear it down. It fails
  closed until a composition implements it.
- `Power.unregisterWakeSource(power, owner, source)` and
  `Power.setWakeSourceEnabled(power, owner, source, enabled)`: the
  owner-side declaration and enable. A change while the source is armed is
  `BadState` until resume disarm drains.
- `Power.selectWakeSource(power, source, selected)`: the service's
  wake-event selection, independent of the owner's enable, through the
  authority-bearing policy operation under the power-policy lock.
- `Power.readWakeSourcePattern(power, source, address)`: export the fixed
  pattern record, so a restarted power service can reconstruct what is
  registered without making every listing record carry 288 bytes.

`swift test --filter PowerWakeSourceCallTests` runs registration, listing,
paging and stale cursors, exact pattern export, independent enable and
selection, authority refusals, fail-closed admission and process teardown
through the real handle tables and resource directory. Its benchmark holds
every call level from 24 to 4,096 registry slots. Nothing composes the space into a kernel yet.

The energy call (§26.5, bank `0x10950`, PW-115) is over
`KernelEnergySpace`, the kernel's owner of the pinned `EnergyLedger` and
of the parallel fixed table that fixes each open account's attribution to
the koid it was opened with. `KernelEnergyState` refuses a table whose
capacity is not exactly the ledger's account capacity, so a valid account
slot can never index outside attribution storage (PW-155). The composition
opens an account for a created process with its process-table slot
(`openProcess`; a slot of 2^24
or more is refused because the paging cursor packs a slot in 24 bits),
closes it when the process's threads have left the CPUs (`closeProcess`,
whose final summary it archives before recycling the slot), and charges
run time through `EnergyAccountingMachine` and driver counter reports
through `withLedger` — the only writers, so nothing a wire client says can
move energy between processes.

- `Power.energyAccounts(power, version, cursor, address, bytes)`: one page
  of the open accounts, oldest first, as 72-byte version-1 records (the
  process's koid, run time and unmodelled run time in nanoseconds, CPU,
  GPU, display and radio microjoules, lost driver reports, and flags — bit
  0 marks a row whose CPU accounting could not be settled to the scan
  instant, exported with the usage the account last held rather than
  dropped or republished as exact). Every row of a page is settled to one
  Boot-clock instant. Cursor zero starts the list; a cursor whose account
  has since closed or been recycled is `BadState` and the reader starts
  again. At most 16 records a call.

`swift test --filter PowerEnergyCallTests` runs the export through the
real handle tables, resource directory and ledger: attribution to the
opening koid across a recycled slot, CPU energy and driver-reported GPU
energy in the rows, paging that visits each account once, the stale-cursor
restart, the final close exported exactly once, authority and malformed-call
refusals, and the flagged unsettleable row. Its benchmark holds a page's
cost level from 16 to 4,096 open accounts. Nothing composes the space into
a kernel yet.

- `Power.shutdown(power, kind)`: power off (`kind` 0) or restart (`kind` 1)
  the machine (§26.4, decision PW-116). The call is synchronous through the
  quiesce and answers the outcome in its first word: 0 accepted (the point
  of no return), 1 a device refused, 2 the platform refused before any
  effect, 3 refused with the rollback unfinished — the machine is degraded
  and the composition's machinery completes it outside the call. The kernel
  side is one operation of `KernelPowerPolicySpace`: the machine requirement
  `powerShutdown` yields the composition's pinned `SystemShutdown` controller
  and the device plane's closures, and the authority-bearing
  `PowerResourcePolicy.shutdown` runs inside it under the power-policy lock,
  so the exclusion of sleep, power-off and restart is the decision the
  controller sees. The fail-closed default refuses as a platform pre-effect
  refusal: nothing is quiesced and the machine runs on. A degraded rollback
  is completed outside the call through `KernelPowerPolicySpace.recoverShutdown`;
  the machine's `powerShutdownRecovery` yields the same controller and resume
  closure, never the platform primitive again.

`swift test --filter PowerShutdownCallTests` runs the transition through
the real handle tables, resource directory, policy and a three-device chain
plane: dependents quiesce before providers with the platform primitive last,
a device refusal resumes exactly the quiesced prefix in reverse order and
never reaches the platform, a platform refusal resumes all three in reverse,
an unfinishable rollback is the degraded answer, an accepted shutdown is
terminal to later calls, and only the Power resource holder reaches the
plane.

- `Power.sleep(power, mode)`: enter suspend-to-idle (`mode` 0) or connected
  standby (`mode` 1) (§26.1–3, decision PW-117) through bank `0x10970`. The
  call is synchronous through the deep-idle cycle and answers the outcome in
  its first word: 0 a wake interrupt, 1 a wake timer, 2 a matching network
  packet, 3 a power-policy wake, 4 wake-source arming failed, 5 a device
  refused, 6 the platform refused before any effect, 7 deep idle returned
  with no latched wake, 8 the rollback or wake-source drain has not
  finished — the machine is degraded and the composition's machinery
  completes it outside the call. A live wake lock or wake timer already owed
  is `Busy`; another transition or the terminal state after shutdown is
  `BadState`; an unsupported mode or composition is `Unsupported`, never a
  silent fallback to another sleep mode. The machine requirements of
  `PowerCallMachine` yield the composition's pinned `SystemSleep` controller,
  the serialized timer evidence, the live periodic maintenance registration
  connected standby must prove, and every board operation of
  `SuspendPlatform`. `powerSleepAdmitted` and `powerSleepFinished` are the
  composition's exact state-machine and trace points; a recovering cycle is
  finished through `KernelPowerPolicySpace.recoverSleep` outside the service
  call, with the same pinned controller, board-operation adapter and lock
  order as the cycle.

`swift test --filter PowerSleepCallTests` runs the transition through the
real handle tables, resource directory, policy, wake-gate and a three-device
chain plane: wake sources arm first, devices suspend dependent before
provider, secondary CPUs park before memory self-refresh preparation and
boot-CPU deep idle, resume reverses the device order, interrupt and timer
wakes cross the wire, connected standby proves its live periodic maintenance
registration, unsupported connected standby touches nothing, a live system
wake lock blocks admission, refusal rollback is exact and leaves the machine
running, an unfinishable rollback is the degraded answer, and only the Power
resource holder reaches the plane. The sleep benchmark in
`PowerSpaceBenchmarkTests` holds the fixed-plane call level from 16 to 4,096
table slots. No kernel composition wires its real timer tables, wake-source
registry or board suspend primitive into the machine requirements yet.

### Publishing the power page (§26.4 rule 2)

The PowerInfo page every client maps read-only has two producers of one
process-visible record: the power service owns the battery or supply facts
(percentage, power state, external supply, low-power mode, the time and
rate fields, the GPU throttle) and the kernel's thermal policy owns the
band and the CPU throttle. Neither may erase the other's fields, so both
publish through the one serialized `PowerPageWriter` (PW-003's sequence
protocol), owned in the kernel by `KernelPowerPage`
(`power-kernel/Sources/TarwinPowerKernel/KernelPowerPage.swift`) over the
composition's pinned page memory, under a leaf lock of its own.

- `Power.publishInfo(power, packed, times, rates)` (bank `0x10980`,
  decision PW-135) is the service's publication: percent low and power
  state high in the first word, external supply low and low-power high in
  the second, the time-to-empty and time-to-full words, draw milliwatts
  low and GPU throttle high in the last — six words, x64's call limit.
  `PowerPageWriter.publishServiceState` revises the record exactly as
  PW-129's thermal revision does for the other half: the kernel's thermal
  band and CPU throttle survive every service publication, the publication
  is stamped with the machine's Boot clock rather than anything the service
  states, and a first baseline takes the thermal band in force from the
  thermal space. An out-of-range field is `InvalidArgument` and changes
  nothing. The composition's `powerInfoPublished` machine requirement is
  the publication hook, bounded and non-sleeping under the page's leaf
  lock; what it wakes is the composition's.

`swift test --filter PowerPublishInfoCallTests` runs the publication
through the real handle tables, resource directory and writer: the service
facts land on the page with the kernel's clock, a thermal revision's band
and throttle survive the next publication, out-of-range fields publish
nothing, and only the Power resource holder publishes. `power-kernel` now
composes the page with the thermal space when both are pinned, but no
platform kernel composition wires the real page memory or publication hook
into a machine yet.
