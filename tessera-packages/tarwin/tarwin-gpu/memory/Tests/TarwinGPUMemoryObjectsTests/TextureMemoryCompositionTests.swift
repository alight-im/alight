import Foundation
import TarwinGPU
import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinMM
import TarwinObject
import XCTest

private func withTextureSpace(
  process: UInt64,
  adapter: UInt64 = compositionAdapter,
  epoch: UInt64 = compositionEpoch,
  operations: UInt64 = KMetalOperation.render,
  textureCapacity: Int = 16,
  _ body: (inout KMetalTextureTable, inout KMetalContext) -> Void
) {
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: textureCapacity)
  textureSlots.withUnsafeMutableBufferPointer { textureSlots in
    guard var textures = KMetalTextureTable(slots: textureSlots),
      var context = KMetalContext(
        process: process, adapter: adapter, id: 74, epoch: epoch,
        operations: operations)
    else { return XCTFail("texture object setup refused") }
    body(&textures, &context)
  }
}

private func powerOfTwoCovering(_ value: Int) -> Int {
  var result = 1
  while result < value { result <<= 1 }
  return result
}

private var readWriteTextureTranslation: GpuTranslationAccess {
  GpuTranslationAccess(read: true, write: true, execute: false)!
}
private var readOnlyTextureTranslation: GpuTranslationAccess {
  GpuTranslationAccess(read: true, write: false, execute: false)!
}

private func texturePlacement(
  offset: UInt64 = UInt64(testPageBytes), bytes: UInt64 = UInt64(testPageBytes),
  access: GpuTranslationAccess = readWriteTextureTranslation
) -> GpuKMetalTextureMemoryPlacement {
  guard let placement = GpuKMetalTextureMemoryPlacement(
    allocationOffset: offset, bytes: bytes, translationAccess: access)
  else { XCTFail("test texture placement refused"); fatalError() }
  return placement
}

private func textureDescriptor(
  memoryBytes: UInt64 = UInt64(testPageBytes)
) -> GpuTextureDescriptor {
  guard let descriptor = GpuTextureDescriptor(
    width: 8, height: 4, depth: 1, layers: 1, mipLevels: 1, sampleCount: 1,
    format: 17, layout: 3, compression: 0, memoryBytes: memoryBytes)
  else { XCTFail("test texture descriptor refused"); fatalError() }
  return descriptor
}

private func publishExactSystemTexture(
  admission: GpuKMetalMemoryAllocationAdmission,
  proof: GpuSystemMemoryCompositionProof,
  context: borrowing KMetalContext,
  textures: inout KMetalTextureTable,
  accountant: inout KMetalMemoryAccountant,
  usage: UInt64 = KMetalTextureUsage.rendering | KMetalTextureUsage.blitSource,
  placement: GpuKMetalTextureMemoryPlacement = texturePlacement(),
  descriptorBytes: UInt64? = nil,
  install: (KMetalTextureAdmission, GpuKMetalTextureMemoryPlacement) -> Bool = { _, _ in true }
) -> GpuKMetalTexturePublication {
  GpuKMetalMemoryComposition.publishSystemTexture(
    admission: admission, proof: proof, context: context,
    textures: &textures, accountant: &accountant,
    binding: 0x91,
    descriptor: textureDescriptor(memoryBytes: descriptorBytes ?? placement.bytes),
    usage: usage, placement: placement, installTexture: install)
}

/// Memory-backed texture publication composes exact charged allocation,
/// object-local extent, protectedness, family installation and drain-gated
/// memory lifetime.
final class KMetalTextureMemoryCompositionTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measurePublication(population: Int) -> Double {
    var result = Double.infinity
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant(
        allocationCapacity: population + 8,
        bucketCapacity: powerOfTwoCovering(max(64, population + 8))
      ) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9400)
        else { XCTFail("allocation admission refused"); return }
        for index in 0..<population {
          guard let filler = KMetalMemoryChargeProof(
            allocation: UInt64(0x7000 + index), process: process,
            adapter: compositionAdapter, epoch: compositionEpoch,
            charge: UInt64(0x8000 + index), bytes: UInt64(testPageBytes),
            backing: .system),
            accountant.admit(filler) != nil
          else { XCTFail("unrelated allocation population refused"); return }
        }
        withTextureSpace(process: process, textureCapacity: 4) { textures, context in
          let rounds = 128
          var best = UInt64.max
          var checksum = UInt64(0)
          for _ in 0..<6 {
            let start = Self.nanoseconds()
            for _ in 0..<rounds {
              guard case .published(let lease) = publishExactSystemTexture(
                admission: admission, proof: proof, context: context,
                textures: &textures, accountant: &accountant)
              else { XCTFail("standing texture publication refused"); return }
              checksum &+= lease.placement.bytes
              XCTAssertTrue(textures.destroy(lease.texture, drained: { true }))
              XCTAssertTrue(
                GpuKMetalMemoryComposition.endTextureLease(lease, accountant: &accountant))
            }
            best = min(best, Self.nanoseconds() - start)
          }
          XCTAssertEqual(checksum % UInt64(testPageBytes), 0)
          result = Double(best) / Double(rounds)
        }
      }
    }
    return result
  }

  func testSystemTexturePublicationPairsExactExtentWithMemoryLifetime() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9300)
        else { return XCTFail("allocation admission refused") }
        withTextureSpace(process: process) { textures, context in
          var installedAdmission: KMetalTextureAdmission? = nil
          var installedPlacement: GpuKMetalTextureMemoryPlacement? = nil
          let publication = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            install: { textureAdmission, placement in
              installedAdmission = textureAdmission
              installedPlacement = placement
              return true
            })
          guard case .published(let lease) = publication else {
            return XCTFail("exact texture publication refused: \(publication)")
          }
          XCTAssertEqual(installedAdmission?.binding, 0x91)
          XCTAssertEqual(installedAdmission?.width, 8)
          XCTAssertEqual(installedAdmission?.height, 4)
          XCTAssertEqual(installedAdmission?.format, 17)
          XCTAssertEqual(installedAdmission?.layout, 3)
          XCTAssertEqual(installedPlacement, lease.placement)
          XCTAssertEqual(lease.placement.allocationOffset, UInt64(testPageBytes))
          XCTAssertEqual(lease.placement.bytes, UInt64(testPageBytes))
          XCTAssertNotNil(lease.dmaTranslation)
          let description = textures.resolve(lease.texture, context: context)
          XCTAssertEqual(description?.binding, 0x91)
          XCTAssertEqual(description?.width, 8)
          XCTAssertEqual(description?.height, 4)
          XCTAssertEqual(description?.usage,
            KMetalTextureUsage.rendering | KMetalTextureUsage.blitSource)
          let snapshot = accountant.snapshot()
          XCTAssertEqual(snapshot.aliasCount, 1)
          XCTAssertEqual(snapshot.useCount, 2)
          XCTAssertEqual(snapshot.sharedBytes, compositionBytes)
          XCTAssertEqual(snapshot.referencedBytes, compositionBytes)
          XCTAssertEqual(snapshot.totalBytes, compositionBytes,
            "texture aliases and translations never charge the allocation twice")

          XCTAssertTrue(textures.destroy(lease.texture, drained: { true }))
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endTextureLease(lease, accountant: &accountant))
          XCTAssertFalse(
            GpuKMetalMemoryComposition.endTextureLease(lease, accountant: &accountant),
            "a texture lease cannot be consumed twice")
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
          XCTAssertEqual(accountant.snapshot().useCount, 0)
          XCTAssertEqual(
            accountant.retire(admission.ticket, chargeReleased: { true }), .released)
          XCTAssertEqual(accountant.snapshot().totalBytes, 0)
        }
      }
    }
  }

  func testTexturePlacementNeverAdmitsExecuteAccess() {
    let executeOnly = GpuTranslationAccess(read: false, write: false, execute: true)!
    XCTAssertNil(
      GpuKMetalTextureMemoryPlacement(
        allocationOffset: 0, bytes: UInt64(testPageBytes), translationAccess: executeOnly))
  }

  func testTexturePublicationRefusesOutOfAllocationExtentAndAccessMismatch() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9301)
        else { return XCTFail() }
        withTextureSpace(process: process) { textures, context in
          let beyond = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            placement: texturePlacement(
              offset: UInt64(testPageBytes), bytes: compositionBytes))
          guard case .refused(.extentMismatch) = beyond else {
            return XCTFail("an extent outside the allocation published: \(beyond)")
          }
          let mismatchedFamilyExtent = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            descriptorBytes: UInt64(testPageBytes / 2))
          guard case .refused(.extentMismatch) = mismatchedFamilyExtent else {
            return XCTFail("a mismatched family extent published: \(mismatchedFamilyExtent)")
          }
          let weakerAccess = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            placement: texturePlacement(access: readOnlyTextureTranslation))
          guard case .refused(.accessMismatch) = weakerAccess else {
            return XCTFail("weaker memory access published: \(weakerAccess)")
          }
          XCTAssertEqual(textures.count, 0)
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
          XCTAssertEqual(accountant.snapshot().useCount, 0)
        }
      }
    }
  }

  func testLiveTextureLeaseBlocksAllocationChargeRetirementUntilDrain() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9308)
        else { return XCTFail() }
        withTextureSpace(process: process) { textures, context in
          guard case .published(let lease) = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant)
          else { return XCTFail("exact texture publication refused") }
          var chargeReleaseAsked = false
          XCTAssertEqual(
            accountant.retire(
              admission.ticket,
              chargeReleased: {
                chargeReleaseAsked = true
                return true
              }),
            .draining,
            "a live texture alias and translation references block charge retirement")
          XCTAssertFalse(chargeReleaseAsked)
          XCTAssertEqual(accountant.snapshot().retiringBytes, compositionBytes)
          XCTAssertTrue(textures.destroy(lease.texture, drained: { true }))
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endTextureLease(lease, accountant: &accountant))
          XCTAssertEqual(
            accountant.retire(admission.ticket, chargeReleased: { true }), .released)
          XCTAssertEqual(accountant.snapshot().totalBytes, 0)
        }
      }
    }
  }

  func testProtectedUsageMustMatchProtectedMemoryExactly() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9302, protected: false)
        else { return XCTFail() }
        withTextureSpace(
          process: process,
          operations: KMetalOperation.render | KMetalOperation.protected
        ) { textures, context in
          let publication = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            usage: KMetalTextureUsage.rendering | KMetalTextureUsage.protected)
          guard case .refused(.protectionMismatch) = publication else {
            return XCTFail("unprotected memory took a protected texture: \(publication)")
          }
          XCTAssertEqual(textures.count, 0)
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
          XCTAssertEqual(accountant.snapshot().useCount, 0)
        }
      }
    }
  }

  func testProtectedMemoryPublishesExactlyProtectedTexture() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9307, protected: true)
        else { return XCTFail() }
        withTextureSpace(
          process: process,
          operations: KMetalOperation.render | KMetalOperation.protected
        ) { textures, context in
          let publication = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            usage: KMetalTextureUsage.rendering | KMetalTextureUsage.protected)
          guard case .published(let lease) = publication else {
            return XCTFail("protected memory/texture composition refused: \(publication)")
          }
          XCTAssertEqual(accountant.snapshot().aliasCount, 1)
          XCTAssertEqual(accountant.snapshot().useCount, 2)
          XCTAssertTrue(textures.destroy(lease.texture, drained: { true }))
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endTextureLease(lease, accountant: &accountant))
          let unprotectedPublication = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            usage: KMetalTextureUsage.rendering)
          guard case .refused(.protectionMismatch) = unprotectedPublication else {
            return XCTFail(
              "protected memory took an unprotected texture: \(unprotectedPublication)")
          }
        }
      }
    }
  }

  func testFailedFamilyTextureInstallRollsBackEveryReference() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9303)
        else { return XCTFail() }
        withTextureSpace(process: process) { textures, context in
          let publication = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            install: { _, _ in false })
          guard case .refused(.objectRefused) = publication else {
            return XCTFail("failed texture installation published: \(publication)")
          }
          XCTAssertEqual(textures.count, 0)
          let snapshot = accountant.snapshot()
          XCTAssertEqual(snapshot.aliasCount, 0)
          XCTAssertEqual(snapshot.useCount, 0)
          XCTAssertEqual(snapshot.sharedBytes, 0)
          XCTAssertEqual(snapshot.referencedBytes, 0)
          XCTAssertEqual(snapshot.totalBytes, compositionBytes)
        }
      }
    }
  }

  func testReferenceCapacityRefusalLeavesNoHalfAcquiredTextureLease() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant(useCapacity: 1) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9304)
        else { return XCTFail() }
        withTextureSpace(process: process) { textures, context in
          let publication = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant)
          guard case .refused(.referenceCapacity) = publication else {
            return XCTFail("exhausted use storage published: \(publication)")
          }
          XCTAssertEqual(textures.count, 0)
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
          XCTAssertEqual(accountant.snapshot().useCount, 0,
            "the DMA reference acquired first is rolled back when the GPU reference cannot be")
        }
      }
    }
  }

  func testPublicationRefusesForeignContextEpochAndAdapter() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9305)
        else { return XCTFail() }
        withTextureSpace(process: process, adapter: compositionAdapter + 1) { textures, context in
          let foreignAdapter = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant)
          guard case .refused(.wrongComposition) = foreignAdapter else {
            return XCTFail("another adapter reused texture memory: \(foreignAdapter)")
          }
        }
        withTextureSpace(process: process, epoch: compositionEpoch + 1) { textures, context in
          let foreignEpoch = publishExactSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant)
          guard case .refused(.wrongComposition) = foreignEpoch else {
            return XCTFail("another epoch reused texture memory: \(foreignEpoch)")
          }
        }
        XCTAssertEqual(accountant.snapshot().aliasCount, 0)
        XCTAssertEqual(accountant.snapshot().useCount, 0)
      }
    }
  }

  func testDeviceLocalTexturePublicationHasNoDmaLifetimeReference() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 145, bytes: compositionBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 4)
      storage.initialize(repeating: DeviceMemoryRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      let apertureBase = UInt64(8 * testPageBytes)
      guard let aperture = GpuMemoryAperture(
        deviceBase: apertureBase, deviceBytes: UInt64(8 * testPageBytes),
        cpuBase: apertureBase, cpuBytes: UInt64(8 * testPageBytes),
        pageBytes: UInt64(testPageBytes)),
        var table = DeviceMemoryTable(
          storage: storage, aperture: aperture, device: compositionDevice)
      else { return XCTFail() }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: compositionBytes, cpuVisible: true),
        let memory = Optional(harness.publish(object)),
        let proof = GpuDeviceMemoryObjects.bind(
          allocation: &allocation, memoryObject: object, memory: memory,
          composition: harness.memory, table: &table,
          base: apertureBase, slotEpoch: compositionEpoch)
      else { return XCTFail("device memory object did not bind") }
      defer { harness.releaseHeader(memory) }

      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .deviceLocal(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9306)
        else { return XCTFail("device-local allocation admission refused") }
        withTextureSpace(process: client.header.pointee.koid) { textures, context in
          let publication = GpuKMetalMemoryComposition.publishDeviceLocalTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            binding: 0x92, descriptor: textureDescriptor(),
            usage: KMetalTextureUsage.rendering,
            placement: texturePlacement(),
            installTexture: { _, _ in true })
          guard case .published(let lease) = publication else {
            return XCTFail("device-local texture publication refused: \(publication)")
          }
          XCTAssertNil(lease.dmaTranslation,
            "device-local texture memory has no DMA mapping reference")
          XCTAssertEqual(accountant.snapshot().aliasCount, 1)
          XCTAssertEqual(accountant.snapshot().useCount, 1)
          XCTAssertTrue(textures.destroy(lease.texture, drained: { true }))
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endTextureLease(lease, accountant: &accountant))
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
          XCTAssertEqual(accountant.snapshot().useCount, 0)
        }
      }
    }
  }

  func testTexturePublicationCostDoesNotScanUnrelatedAllocations() {
    let few = measurePublication(population: 8)
    let many = measurePublication(population: 128)
    print("texture publication/lease drain: \(few) ns beside 8 allocations, \(many) ns beside 128")
    XCTAssertLessThan(many, few * 3 + 200)
  }
}
