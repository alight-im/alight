import TarwinGPU
import TarwinKMetal

/// Why admission of one verified firmware image and its charged memory could
/// not compose. These are exact serialized-composition failures; no partial
/// publication remains when one is returned.
public enum GpuKMetalFirmwareAdmissionRefusal: Equatable {
  /// The charged allocation identity, byte count or residence class is not
  /// the frozen memory proof's.
  case allocationMismatch
  /// The adapter/device/slot-epoch triple, charge proof or image evidence is
  /// not one exact composition for this accountant and firmware controller.
  case compositionMismatch
  /// The memory accountant refused the unique allocation or its backing
  /// capacity. The never-published firmware admission was rolled back.
  case accountantRefused
  /// The accountant had no exact firmware-use reference slot. The
  /// never-published allocation and firmware admissions were rolled back.
  case referenceCapacity
  /// The firmware controller refused the verified image or memory proof.
  case firmwareRefused
}

/// The result of composing one charged firmware-image allocation.
public enum GpuKMetalFirmwareImageAdmission: Equatable {
  case admitted(GpuKMetalFirmwareImageLease)
  case refused(GpuKMetalFirmwareAdmissionRefusal)

  public var lease: GpuKMetalFirmwareImageLease? {
    guard case .admitted(let lease) = self else { return nil }
    return lease
  }
}

/// Paired lifetime of one admitted firmware image. The memory-accountant
/// allocation counts its bytes once; `admissionUse` is the exact firmware
/// reference that keeps those bytes charged while the controller holds the
/// image. `image` is never authority by itself: every mutation validates the
/// pair again in the same serialized owner.
public struct GpuKMetalFirmwareImageLease: Equatable {
  public let admission: GpuKMetalMemoryAllocationAdmission
  public let backing: GpuKMetalFirmwareImageBacking
  public let image: KMetalFirmwareImage
  public let admissionUse: KMetalMemoryUseTicket

  internal init(
    admission: GpuKMetalMemoryAllocationAdmission,
    backing: GpuKMetalFirmwareImageBacking,
    image: KMetalFirmwareImage,
    admissionUse: KMetalMemoryUseTicket
  ) {
    self.admission = admission
    self.backing = backing
    self.image = image
    self.admissionUse = admissionUse
  }
}

/// Paired lifetime of one start transaction. Every start, including one the
/// adapter later refuses after seeing the image, may install device or IOMMU
/// state. `use` therefore remains until the composition consumes positive
/// drain evidence together with the controller's matching start reference.
public struct GpuKMetalFirmwareStartLease: Equatable {
  public let transaction: KMetalFirmwareTicket
  public let use: KMetalMemoryUseTicket

  internal init(transaction: KMetalFirmwareTicket, use: KMetalMemoryUseTicket) {
    self.transaction = transaction
    self.use = use
  }
}

/// Composition between verified firmware images and KMetal memory pressure
/// (Tarwin.md sections 22.5 rule 2 and 22.7 rules 1 and 2).
///
/// The two owners answer different questions. `KMetalFirmwareController`
/// knows whether immutable verified image evidence may enter firmware and
/// when start-transaction references drained. `KMetalMemoryAccountant` knows
/// that the allocation is uniquely charged and which external references
/// block process-charge retirement. Joining them by hand historically let a
/// driver admit one side without the other or drain the controller reference
/// while pressure accounting still named a different use. This boundary makes
/// admission, start-reference drain and image retirement paired operations.
///
/// Every operation is serialized by the owning driver service, allocates
/// nothing and uses only the generation-indexed lookups of the two tables.
public enum GpuKMetalFirmwareMemoryComposition {
  private static func admissionUseMatches(
    _ lease: GpuKMetalFirmwareImageLease,
    accountant: borrowing KMetalMemoryAccountant
  ) -> Bool {
    guard let use = accountant.resolveUse(lease.admissionUse),
      use.allocation == lease.admission.ticket,
      use.kind == .firmware,
      let allocation = accountant.resolve(lease.admission.ticket),
      allocation.allocation == lease.backing.allocation,
      allocation.bytes == lease.backing.bytes,
      allocation.backing == lease.backing.memoryBacking
    else { return false }
    return true
  }

  /// Admit one frozen verified image, its unique charged allocation and the
  /// admission-lifetime firmware memory reference as one operation.
  ///
  /// `backing` must be the memory owner's exact residence proof for the same
  /// charged allocation; `evidence` must be the verified-module path's exact
  /// image evidence. `adapter` binds the trusted registry device identity to
  /// the driver adapter and slot epoch of both tables. If any side refuses,
  /// every admission made earlier in this serialized operation is discarded
  /// through the rollback path that applies only before publication. The
  /// kernel charge itself is neither created nor released here: it remains
  /// the allocation owner's exactly as it was before a refused publication.
  public static func admitFirmwareImage(
    allocation: borrowing GpuAllocation,
    backing proof: GpuKMetalFirmwareImageBacking,
    evidence: KMetalFirmwareEvidence,
    adapter: GpuAdapterFacts,
    accountant: inout KMetalMemoryAccountant,
    firmware: inout KMetalFirmwareController,
    charge: UInt64,
    protected: Bool = false
  ) -> GpuKMetalFirmwareImageAdmission {
    guard allocation.chargedProcess != nil,
      allocation.id == proof.allocation,
      allocation.bytes == proof.bytes,
      allocation.backing == proof.backing,
      evidence.bytes == proof.bytes
    else { return .refused(.allocationMismatch) }
    let backing = GpuKMetalMemoryBackingComposition.firmwareImage(proof)
    if proof.backing == .deviceLocal {
      guard allocation.deviceMemoryBindingMatches(device: adapter.device)
      else { return .refused(.allocationMismatch) }
    }
    guard !adapter.replacing,
      adapter.adapter == accountant.adapter,
      adapter.slotEpoch == accountant.epoch,
      adapter.device == proof.device,
      adapter.slotEpoch == proof.slotEpoch,
      let chargeProof = GpuKMetalMemoryComposition.chargeProof(
        allocation: allocation, backing: backing, adapter: adapter,
        charge: charge, protected: protected)
    else { return .refused(.compositionMismatch) }

    guard let image = firmware.admit(memory: proof.memory, evidence: evidence)
    else { return .refused(.firmwareRefused) }
    guard let allocationTicket = accountant.admit(chargeProof) else {
      _ = firmware.discardAdmission(image)
      return .refused(.accountantRefused)
    }
    guard let admissionUse = accountant.beginUse(
      allocationTicket, kind: .firmware, cpuReadable: false)
    else {
      _ = accountant.discardAdmission(allocationTicket)
      _ = firmware.discardAdmission(image)
      return .refused(.referenceCapacity)
    }
    let admission = GpuKMetalMemoryAllocationAdmission(
      ticket: allocationTicket, charge: chargeProof, backing: backing)
    return .admitted(
      GpuKMetalFirmwareImageLease(
        admission: admission, backing: proof, image: image, admissionUse: admissionUse))
  }

  /// Begin one firmware start transaction and the exact memory reference
  /// that represents the device/IOMMU state it may install. The accountant
  /// reference is acquired before the controller transaction is visible; if
  /// the controller then refuses, that never-published reference is ended
  /// before nil is returned.
  public static func beginFirmwareStart(
    _ lease: GpuKMetalFirmwareImageLease,
    accountant: inout KMetalMemoryAccountant,
    firmware: inout KMetalFirmwareController
  ) -> GpuKMetalFirmwareStartLease? {
    guard admissionUseMatches(lease, accountant: accountant),
      firmware.resolve(lease.image) != nil,
      let use = accountant.beginUse(
        lease.admission.ticket, kind: .firmware, cpuReadable: false)
    else { return nil }
    guard let transaction = firmware.beginStart(lease.image) else {
      _ = accountant.endUse(use)
      return nil
    }
    return GpuKMetalFirmwareStartLease(transaction: transaction, use: use)
  }

  /// Consume positive device/IOMMU drain evidence for one start reference.
  /// The use ticket must belong to the image allocation and the controller
  /// must still hold a matching undrained start reference. One successful
  /// call consumes both exactly once; a stale ticket, active/pending image,
  /// in-flight firmware transaction or foreign memory use changes nothing.
  public static func firmwareStartReferenceDrained(
    _ start: GpuKMetalFirmwareStartLease,
    image lease: GpuKMetalFirmwareImageLease,
    accountant: inout KMetalMemoryAccountant,
    firmware: inout KMetalFirmwareController
  ) -> Bool {
    guard admissionUseMatches(lease, accountant: accountant),
      let use = accountant.resolveUse(start.use),
      use.allocation == lease.admission.ticket,
      use.kind == .firmware,
      let references = firmware.undrainedStartReferences(of: lease.image),
      references != 0,
      firmware.imageReferenceDrained(lease.image)
    else { return false }
    return accountant.endUse(start.use)
  }

  /// Close the image and retire it when every start reference and device or
  /// IOMMU translation drained. While the controller answers `.draining`,
  /// the admission memory use remains live and the bytes remain counted. On
  /// `.released` that exact admission use is consumed in the same serialized
  /// operation, so the allocation can retire once no other reference exists.
  public static func retireFirmwareImage(
    _ lease: GpuKMetalFirmwareImageLease,
    accountant: inout KMetalMemoryAccountant,
    firmware: inout KMetalFirmwareController,
    translationDrained: () -> Bool
  ) -> KMetalFirmwareImageRelease {
    guard admissionUseMatches(lease, accountant: accountant) else { return .refused }
    let release = firmware.retire(lease.image, translationDrained: translationDrained)
    guard release == .released else { return release }
    guard accountant.endUse(lease.admissionUse) else { return .refused }
    return .released
  }

  /// Retire the unique charged allocation after its image and every other
  /// alias or external use has drained. This validates the exact backing
  /// composition again before delegating to the accountant's generation-
  /// indexed retirement; `chargeReleased` is positive kernel process-
  /// footprint release evidence, never merely the disappearance of a client
  /// handle or firmware object.
  public static func retireFirmwareAllocation(
    _ lease: GpuKMetalFirmwareImageLease,
    accountant: inout KMetalMemoryAccountant,
    chargeReleased: () -> Bool
  ) -> KMetalMemoryAllocationRelease {
    guard let allocation = accountant.resolve(lease.admission.ticket),
      lease.admission.backing == .firmwareImage(lease.backing),
      allocation.allocation == lease.backing.allocation,
      allocation.bytes == lease.backing.bytes,
      allocation.backing == lease.backing.memoryBacking
    else { return .refused }
    return accountant.retire(lease.admission.ticket, chargeReleased: chargeReleased)
  }
}
