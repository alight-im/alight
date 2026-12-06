import TarwinTime
import Testing

@Suite struct ParavirtualHypervisorTests {
  private func tarwinHostCpuid(_ leaf: UInt32) -> X64CpuidLeaf {
    let identity = ParavirtualGuestABI.tarwinIdentity
    let kvm = ParavirtualGuestABI.kvmSignature
    switch leaf {
    case 1:
      return (0, 0, 1 << 31, 0)
    case ParavirtualGuestABI.x64Base:
      return (ParavirtualGuestABI.x64CompatibleBase + 1, identity[0], identity[1], identity[2])
    case ParavirtualGuestABI.x64CompatibleBase:
      return (ParavirtualGuestABI.x64CompatibleBase + 1, kvm[0], kvm[1], kvm[2])
    case ParavirtualGuestABI.x64CompatibleBase + 1:
      return (
        ParavirtualGuestABI.x64ClockFeature | ParavirtualGuestABI.x64StealTimeFeature
          | ParavirtualGuestABI.x64KickFeature | ParavirtualGuestABI.x64YieldFeature
          | ParavirtualGuestABI.x64StableClockFeature,
        0, 0, 0)
    default:
      return (0, 0, 0, 0)
    }
  }

  @Test func x64GuestDetectsTarwinThroughTheLeavesTheHostServes() throws {
    let presence = try #require(ParavirtualHypervisor.x64(cpuid: tarwinHostCpuid))
    #expect(presence.tarwin)
    #expect(presence.clock && presence.stealTime && presence.kick && presence.yield)
    #expect(presence.stableClock)
    #expect(presence.featureBase == ParavirtualGuestABI.x64CompatibleBase)
  }

  @Test func x64BareMetalAndUnknownHypervisorsDoNotInventFeatures() {
    // Bare metal: leaf 1's hypervisor bit is clear even when the hypervisor
    // leaves happen to return nonzero noise.
    #expect(ParavirtualHypervisor.x64 { _ in (0x4000_0001, 1, 2, 3) } == nil)

    // A hypervisor with no recognized paravirtual interface is detected as a
    // hypervisor, but every paravirtual feature remains absent.
    let unknown = ParavirtualHypervisor.x64 { leaf in
      if leaf == 1 { return (0, 0, 1 << 31, 0) }
      if leaf == ParavirtualGuestABI.x64Base { return (ParavirtualGuestABI.x64Base, 9, 9, 9) }
      return (0, 0, 0, 0)
    }
    #expect(unknown != nil)
    #expect(unknown?.tarwin == false)
    #expect(unknown?.clock == false)
    #expect(unknown?.stealTime == false)
    #expect(unknown?.kick == false)
  }

  @Test func x64FindsAStackedCompatibleInterfaceWithoutAcceptingAMalformedOne() throws {
    let kvm = ParavirtualGuestABI.kvmSignature
    let stackedBase = ParavirtualGuestABI.x64Base + 0x300
    let presence = try #require(
      ParavirtualHypervisor.x64 { leaf in
        switch leaf {
        case 1:
          return (0, 0, 1 << 31, 0)
        case ParavirtualGuestABI.x64Base:
          // Another hypervisor's own signature occupies the first block.
          return (ParavirtualGuestABI.x64Base, 0x1111_1111, 0x2222_2222, 0x3333_3333)
        case stackedBase:
          return (stackedBase + 1, kvm[0], kvm[1], kvm[2])
        case stackedBase + 1:
          return (ParavirtualGuestABI.x64StealTimeFeature, 0, 0, 0)
        default:
          return (0, 0, 0, 0)
        }
      })
    #expect(!presence.tarwin)
    #expect(presence.stealTime)
    #expect(!presence.clock && !presence.kick && !presence.yield)
    #expect(!presence.stableClock)
    #expect(presence.featureBase == stackedBase)

    // The signature alone is not enough: when the block's maximum leaf does
    // not cover the feature leaf, no feature word may be manufactured.
    let malformed = ParavirtualHypervisor.x64 { leaf in
      switch leaf {
      case 1: return (0, 0, 1 << 31, 0)
      case ParavirtualGuestABI.x64Base: return (ParavirtualGuestABI.x64Base, kvm[0], kvm[1], kvm[2])
      case ParavirtualGuestABI.x64Base + 1:
        return (ParavirtualGuestABI.x64StealTimeFeature, 0, 0, 0)
      default: return (0, 0, 0, 0)
      }
    }
    #expect(malformed?.stealTime == false)
    #expect(malformed?.featureBase == 0)
  }

  @Test func x64DetectionIsBoundedEvenWhenEveryLeafIsMeaningless() {
    var leavesRead = 0
    let presence = ParavirtualHypervisor.x64 { leaf in
      leavesRead += 1
      return leaf == 1 ? (0, 0, 1 << 31, 0) : (0, 0, 0, 0)
    }
    #expect(presence != nil)
    // The architecture has exactly 256 possible 0x100-leaf interface blocks;
    // leaf 1 and the base-signature sample are the only other required reads.
    #expect(leavesRead <= 258)
  }

  @Test func armGuestDetectsThroughSMCCCAndRefusesTheAbsentConduit() throws {
    let identity = ParavirtualGuestABI.tarwinIdentity
    let arm = try #require(
      ParavirtualHypervisor.arm { x0, x1 in
        switch x0 {
        case ParavirtualGuestABI.smcccVersion:
          return [0x1_0001, 0, 0, 0]
        case ParavirtualGuestABI.armVendorUID:
          return [
            UInt64(identity[0]), UInt64(identity[1]), UInt64(identity[2]), UInt64(identity[3]),
          ]
        case ParavirtualGuestABI.smcccArchFeatures:
          return [x1 == ParavirtualGuestABI.armTimeFeatures ? 0 : UInt64(bitPattern: -1), 0, 0, 0]
        case ParavirtualGuestABI.armTimeFeatures:
          return [x1 == ParavirtualGuestABI.armStealTime ? 0 : UInt64(bitPattern: -1), 0, 0, 0]
        default:
          return [UInt64(bitPattern: -1), 0, 0, 0]
        }
      })
    #expect(arm.tarwin)
    #expect(arm.clock && arm.stealTime && arm.kick && arm.yield)
    #expect(ParavirtualHypervisor.arm { _, _ in nil } == nil)
  }

  @Test func armForeignAndUnsupportedHypervisorsExposeOnlyWhatTheyProve() throws {
    // SMCCC 1.1 exists but PV_TIME and Tarwin's vendor UID do not.
    let foreign = try #require(
      ParavirtualHypervisor.arm { x0, _ in
        x0 == ParavirtualGuestABI.smcccVersion
          ? [0x1_0002, 0, 0, 0]
          : [UInt64(bitPattern: -1), 0, 0, 0]
      })
    #expect(!foreign.tarwin)
    #expect(foreign.clock)
    #expect(!foreign.stealTime && !foreign.kick && !foreign.yield)

    // A pre-1.1 SMCCC conduit has no architectural way to prove PV_TIME.
    #expect(
      ParavirtualHypervisor.arm { x0, _ in
        x0 == ParavirtualGuestABI.smcccVersion
          ? [0x1_0000, 0, 0, 0]
          : [0, 0, 0, 0]
      } == nil)
  }

  @Test func rv64UsesExactlyTheProbedExtensions() {
    let standardOnly = ParavirtualHypervisor.rv { $0 == ParavirtualGuestABI.sbiStealTime }
    #expect(!standardOnly.tarwin)
    #expect(standardOnly.clock && standardOnly.stealTime)
    #expect(!standardOnly.kick && !standardOnly.yield)

    let tarwin = ParavirtualHypervisor.rv {
      $0 == ParavirtualGuestABI.sbiStealTime || $0 == ParavirtualGuestABI.sbiTarwin
    }
    #expect(tarwin.tarwin)
    #expect(tarwin.clock && tarwin.stealTime && tarwin.kick && tarwin.yield)

    let bareSBI = ParavirtualHypervisor.rv { _ in false }
    #expect(bareSBI.clock)
    #expect(!bareSBI.stealTime && !bareSBI.kick && !bareSBI.yield)
  }
}
