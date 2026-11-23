// Kernel operation admission for the fixed entitlement names of Tarwin.md
// section 25.4. These functions are deliberately operation-specific: a
// caller cannot turn one bit test into authority for a different governed
// object, and every decision uses the process's effective entitlement mask
// (the signed image mask intersected with its job ceiling) rather than the
// image's unbounded claims.

/// Admission for entering the Deadline scheduling class. Section 12.3 has no
/// privileged-resource substitute for `tessera.scheduling.realtime`; the job
/// policy's separate budget cap is scheduler state, not entitlement evidence.
public func deadlineSchedulingPermitted(signedMask: UInt64, jobCeiling: UInt64) -> Bool {
  entitlementGranted(.realtimeScheduling, signedMask: signedMask, jobCeiling: jobCeiling)
}

/// Admission for creating a virtual machine. Section 23.1 admits either the
/// process's effective `tessera.hypervisor` entitlement or the boot-time
/// Hypervisor resource. `hypervisorResourceAuthorized` is the object layer's
/// evidence that the presented handle is that exact live resource; a bare
/// service identity, process identifier or entitlement-shaped integer is not
/// resource authority.
public func virtualMachineCreationPermitted(
  signedMask: UInt64, jobCeiling: UInt64, hypervisorResourceAuthorized: Bool
) -> Bool {
  if hypervisorResourceAuthorized { return true }
  return entitlementGranted(.hypervisor, signedMask: signedMask, jobCeiling: jobCeiling)
}

/// The higher application footprint limit of section 13.10 exists only when
/// the effective entitlement carries `tessera.memory.extended-limit`. Without
/// it composition uses the device-class policy limit; there is no partial or
/// temporary grant form.
public func extendedMemoryFootprintLimitPermitted(
  signedMask: UInt64, jobCeiling: UInt64
) -> Bool {
  entitlementGranted(.extendedMemoryLimit, signedMask: signedMask, jobCeiling: jobCeiling)
}


/// Admission for the driver-only memory operations (contiguous memory objects
/// and cache-policy changes, MM-068): the effective mask must carry
/// `tessera.driver`. No other entitlement stands in for it.
public func driverMemoryOperationPermitted(signedMask: UInt64, jobCeiling: UInt64) -> Bool {
  entitlementGranted(.driver, signedMask: signedMask, jobCeiling: jobCeiling)
}

/// Admission for making the system wake: arming a timer as a wake source
/// (section 17.2 rule 2) and `Power.scheduleWake` (section 26.2). The
/// effective mask must carry `tessera.power.wake` (TW-038); no resource
/// handle stands in for it.
public func wakeSourcePermitted(signedMask: UInt64, jobCeiling: UInt64) -> Bool {
  entitlementGranted(.powerWake, signedMask: signedMask, jobCeiling: jobCeiling)
}

/// Admission for acquiring a `Cpu` or `Network` `WakeLock` (section 26.2):
/// such a lock keeps the machine from sleeping on the caller's word alone,
/// so the effective mask must carry `tessera.power.wakelock` (TW-038). The
/// other kinds are admitted by what the process is doing (front-most,
/// playing audio), which the power calls decide; this answer is neither
/// asked nor sufficient for them.
public func systemWakeLockPermitted(signedMask: UInt64, jobCeiling: UInt64) -> Bool {
  entitlementGranted(.powerWakeLock, signedMask: signedMask, jobCeiling: jobCeiling)
}
