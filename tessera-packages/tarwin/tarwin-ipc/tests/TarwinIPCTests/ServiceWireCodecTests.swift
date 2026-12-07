import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Behavioral coverage for the shared fixed-storage service wire codec. The
/// byte examples are wire-contract behavior: little-endian scalars, natural
/// alignment inside eight-byte blocks, counted bytes padded as a block, exact
/// optional presence values and handle indexes validated against transport
/// evidence.
final class ServiceWireCodecTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func parseHeader(_ bytes: [UInt8]) -> ServiceWireHeader? {
    bytes.withUnsafeBytes { unsafe ServiceWireHeader(parsing: $0) }
  }

  func testHeaderShapesRoundTripAndPreserveProtocolHighBits() {
    let cases: [(UInt64, UInt32, ServiceWireMessageKind)] = [
      (9, 0, .request),
      (9, ServiceWireFormat.responseFlag, .response),
      (9, ServiceWireFormat.responseFlag | ServiceWireFormat.errorFlag, .errorResponse),
      (0, ServiceWireFormat.eventFlag, .event),
      (9, ServiceWireFormat.responseFlag | 0x8000_0000, .response),
    ]
    for (transaction, flags, kind) in cases {
      var bytes = [UInt8](repeating: 0, count: 24)
      let wrote = bytes.withUnsafeMutableBytes { output in
        unsafe ServiceWireHeader(transaction: transaction, ordinal: 77, flags: flags, version: 3)
          .write(into: output)
      }
      XCTAssertTrue(wrote)
      let parsed = parseHeader(bytes)
      XCTAssertEqual(parsed?.kind, kind)
      XCTAssertEqual(parsed?.transaction, transaction)
      XCTAssertEqual(parsed?.ordinal, 77)
      XCTAssertEqual(parsed?.flags, flags)
      XCTAssertEqual(parsed?.version, 3)
    }
  }

  func testHeaderRejectsContradictoryTransportShape() {
    XCTAssertNil(parseHeader([UInt8](repeating: 0, count: 23)))
    for (transaction, flags) in [
      (UInt64(0), UInt32(0)),
      (UInt64(0), ServiceWireFormat.responseFlag),
      (UInt64(7), ServiceWireFormat.errorFlag),
      (UInt64(7), ServiceWireFormat.eventFlag),
      (UInt64(7), ServiceWireFormat.eventFlag | ServiceWireFormat.responseFlag),
      (UInt64(0), ServiceWireFormat.eventFlag | ServiceWireFormat.errorFlag),
    ] {
      var bytes = [UInt8](repeating: 0, count: 24)
      for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: transaction >> UInt64(index * 8)) }
      for index in 0..<4 { bytes[16 + index] = UInt8(truncatingIfNeeded: flags >> UInt32(index * 8)) }
      XCTAssertNil(parseHeader(bytes), "transaction \(transaction), flags \(flags)")
    }
  }

  func testScalarEncodingUsesNaturalAlignmentAndWireByteOrder() {
    var bytes = [UInt8](repeating: 0, count: 40)
    let result = bytes.withUnsafeMutableBytes { output -> (Bool, Int) in
      var writer = unsafe ServiceWireWriter(into: output)
      let ok = writer.writeUInt8(0xaa)
        && writer.writeUInt16(0x1234)
        && writer.writeUInt32(0x5566_7788)
        && writer.writeUInt64(0x0102_0304_0506_0708)
        && writer.writeBool(true)
        && writer.writeHandleIndex(nil)
        && writer.writeOptionalPresence(true)
      return (ok, writer.position)
    }
    XCTAssertEqual(result.0, true)
    XCTAssertEqual(result.1, 32)
    XCTAssertEqual(Array(bytes[0..<16]), [
      0xaa, 0, 0x34, 0x12, 0x88, 0x77, 0x66, 0x55,
      0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01,
    ])
    XCTAssertEqual(Array(bytes[16..<32]), [
      1, 0, 0, 0, 0xff, 0xff, 0xff, 0xff,
      1, 0, 0, 0, 0, 0, 0, 0,
    ])

    let decoded = bytes[0..<32].withUnsafeBytes { input -> (
      UInt8, UInt16, UInt32, UInt64, Bool, ServiceWireHandleReference, Bool, Bool
    )? in
      var reader = unsafe ServiceWireReader(reading: input)
      guard let byte = reader.readUInt8(), let short = reader.readUInt16(),
        let word = reader.readUInt32(), let wide = reader.readUInt64(),
        let boolean = reader.readBool(), let handle = reader.readHandleIndex(handleCount: 4),
        let present = reader.readOptionalPresence()
      else { return nil }
      return (byte, short, word, wide, boolean, handle, present, reader.finish())
    }
    XCTAssertEqual(decoded?.0, 0xaa)
    XCTAssertEqual(decoded?.1, 0x1234)
    XCTAssertEqual(decoded?.2, 0x5566_7788)
    XCTAssertEqual(decoded?.3, 0x0102_0304_0506_0708)
    XCTAssertEqual(decoded?.4, true)
    XCTAssertNil(decoded?.5.index)
    XCTAssertEqual(decoded?.6, true)
    XCTAssertEqual(decoded?.7, true)
  }

  func testCountedBytesRoundTripAsOnePaddedInlineBlock() {
    var bytes = [UInt8](repeating: 0, count: 24)
    let payload: [UInt8] = [5, 6, 7]
    let encoded = bytes.withUnsafeMutableBytes { output -> (Bool, Int) in
      var writer = unsafe ServiceWireWriter(into: output)
      let ok = payload.withUnsafeBytes { writer.writeByteVector($0) }
      return (ok, writer.position)
    }
    XCTAssertEqual(encoded.0, true)
    XCTAssertEqual(encoded.1, 16)
    XCTAssertEqual(Array(bytes[0..<16]), [3, 0, 0, 0, 0, 0, 0, 0, 5, 6, 7, 0, 0, 0, 0, 0])

    let decoded = bytes[0..<16].withUnsafeBytes { input -> ([UInt8], Bool)? in
      var reader = unsafe ServiceWireReader(reading: input)
      guard let vector = unsafe reader.readByteVector() else { return nil }
      return (Array(vector), reader.finish())
    }
    XCTAssertEqual(decoded?.0, payload)
    XCTAssertEqual(decoded?.1, true)

    var shifted = [UInt8](repeating: 0, count: 32)
    let shiftedPayload: [UInt8] = [1, 2]
    let shiftedEnd = shifted.withUnsafeMutableBytes { output -> Int in
      var writer = unsafe ServiceWireWriter(into: output)
      XCTAssertTrue(writer.writeUInt8(0xaa))
      XCTAssertTrue(shiftedPayload.withUnsafeBytes { writer.writeByteVector($0) })
      return writer.position
    }
    XCTAssertEqual(shiftedEnd, 24)
    XCTAssertEqual(Array(shifted[0..<24]), [
      0xaa, 0, 0, 0, 0, 0, 0, 0,
      2, 0, 0, 0, 0, 0, 0, 0,
      1, 2, 0, 0, 0, 0, 0, 0,
    ])
  }

  func testReaderRefusesMalformedScalarAndCountedRepresentations() {
    func decode(_ bytes: [UInt8], _ read: (inout ServiceWireReader) -> Bool) -> Bool {
      bytes.withUnsafeBytes { input in
        var reader = unsafe ServiceWireReader(reading: input)
        return read(&reader)
      }
    }
    XCTAssertTrue(decode([2]) { $0.readBool() == nil })
    XCTAssertTrue(decode([1, 9, 0x34, 0x12]) {
      guard $0.readUInt8() == 1 else { return false }
      return $0.readUInt16() == nil
    })
    XCTAssertTrue(decode([2, 0, 0, 0, 0, 0, 0, 0]) { $0.readOptionalPresence() == nil })
    XCTAssertTrue(decode([1, 0, 0, 0]) { $0.readHandleIndex(handleCount: 1) == nil })
    XCTAssertTrue(decode([0xff, 0xff, 0xff, 0xff]) {
      guard let handle = $0.readHandleIndex(handleCount: 1) else { return false }
      return handle.index == nil
    })
    XCTAssertTrue(decode([2, 0, 0, 0]) {
      guard let handle = $0.readHandleIndex(handleCount: 3) else { return false }
      return handle.index == 2
    })
    XCTAssertTrue(decode([9, 0, 0, 0, 0, 0, 0, 0, 1]) { $0.readByteVector() == nil })
    XCTAssertTrue(decode([2, 0, 0, 0, 0, 0, 0, 0, 1]) {
      $0.readVectorCount(minimumElementSize: 1) == nil
    })
    XCTAssertTrue(decode([1, 0, 0, 0, 0, 0, 0, 0, 1]) {
      $0.readVectorCount(minimumElementSize: 1) == 1
    })
    XCTAssertTrue(decode([0, 0, 0, 0, 0, 0, 0, 0]) {
      guard let vector = $0.readByteVector() else { return false }
      return vector.count == 0
    })
  }

  func testVectorBeginEndUsesExactMachineCountAndCanonicalPadding() {
    var bytes = [UInt8](repeating: 0, count: 32)
    let encoded = bytes.withUnsafeMutableBytes { output -> (Bool, Int) in
      var writer = unsafe ServiceWireWriter(into: output)
      let ok = writer.beginVector(count: 3)
        && writer.writeUInt16(1) && writer.writeUInt16(2) && writer.writeUInt16(3)
        && writer.endVector()
      return (ok, writer.position)
    }
    XCTAssertEqual(encoded.0, true)
    XCTAssertEqual(encoded.1, 16)
    XCTAssertEqual(Array(bytes[0..<16]), [
      3, 0, 0, 0, 0, 0, 0, 0,
      1, 0, 2, 0, 3, 0, 0, 0,
    ])

    let decoded = bytes[0..<16].withUnsafeBytes { input -> ([UInt16], Bool)? in
      var reader = unsafe ServiceWireReader(reading: input)
      guard let count = reader.beginVector(minimumElementSize: 2), count == 3,
        let first = reader.readUInt16(), let second = reader.readUInt16(),
        let third = reader.readUInt16(), reader.endVector(), reader.finish()
      else { return nil }
      return ([first, second, third], true)
    }
    XCTAssertEqual(decoded?.0, [1, 2, 3])
    XCTAssertEqual(decoded?.1, true)

    let negative = bytes.withUnsafeMutableBytes { output -> Bool in
      var writer = unsafe ServiceWireWriter(into: output)
      return writer.beginVector(count: -1)
    }
    XCTAssertFalse(negative)
  }

  func testUTF8EvidenceNamesTheBadByteAndBoundsWholeScalars() {
    func offsets(_ bytes: [UInt8]) -> (Int?, Int?, Int?) {
      bytes.withUnsafeBytes { input in
        (
          unsafe serviceWireInvalidUTF8Offset(input),
          unsafe serviceWireUTF8PrefixCount(input, maximumCount: input.count),
          unsafe serviceWireUTF8PrefixCount(input, maximumCount: 2)
        )
      }
    }

    let good = offsets([0x41, 0xce, 0xbb, 0x42])
    XCTAssertEqual(good.0, nil)
    XCTAssertEqual(good.1, 4)
    XCTAssertEqual(good.2, 1, "the two-byte limit excludes the whole two-byte scalar")

    let truncated = offsets([0x41, 0xe2, 0x82])
    XCTAssertEqual(truncated.0, 1)
    XCTAssertNil(truncated.1)

    let badContinuation = offsets([0x41, 0xe2, 0x41, 0xac])
    XCTAssertEqual(badContinuation.0, 2)
    XCTAssertNil(badContinuation.1)

    let overlong = offsets([0xc0, 0x80])
    XCTAssertEqual(overlong.0, 0)
    XCTAssertNil(overlong.1)
  }

  func testStringReaderRequiresWellFormedUTF8() {
    func roundTripString(_ payload: [UInt8]) -> [UInt8]? {
      var storage = [UInt8](repeating: 0, count: 24)
      let end = storage.withUnsafeMutableBytes { output -> Int? in
        var writer = unsafe ServiceWireWriter(into: output)
        return payload.withUnsafeBytes { writer.writeByteVector($0) } ? writer.finish() : nil
      }
      guard let end else { return nil }
      return storage[0..<end].withUnsafeBytes { input in
        var reader = unsafe ServiceWireReader(reading: input)
        guard let decoded = unsafe reader.readString(), reader.finish() else { return nil }
        return Array(decoded)
      }
    }
    XCTAssertEqual(roundTripString([0x41, 0xce, 0xbb]), [0x41, 0xce, 0xbb])
    XCTAssertNil(roundTripString([0xc0, 0x80]))
    XCTAssertNil(roundTripString([0xe2, 0x82]))
    XCTAssertNil(roundTripString([0xed, 0xa0, 0x80]))
  }

  func testFinishPadsAndReaderRejectsTrailingBytes() {
    var bytes = [UInt8](repeating: 0, count: 16)
    let finished = bytes.withUnsafeMutableBytes { output in
      var writer = unsafe ServiceWireWriter(into: output)
      return writer.writeUInt8(7) ? writer.finish() : nil
    }
    XCTAssertEqual(finished, 8)
    XCTAssertEqual(Array(bytes[0..<8]), [7, 0, 0, 0, 0, 0, 0, 0])

    let exact = bytes[0..<8].withUnsafeBytes { input -> Bool in
      var reader = unsafe ServiceWireReader(reading: input)
      return reader.readUInt8() == 7 && reader.finish()
    }
    XCTAssertTrue(exact)
    let trailing = bytes[0..<9].withUnsafeBytes { input -> Bool in
      var reader = unsafe ServiceWireReader(reading: input)
      return reader.readUInt8() == 7 && reader.finish()
    }
    XCTAssertFalse(trailing)
  }

  func testHandleStagingPreservesFieldOrderAndSentinel() {
    var bytes = [UInt8](repeating: 0, count: 8)
    var handleStorage = [UInt64](repeating: 0, count: 2)
    let encoded = bytes.withUnsafeMutableBytes { output in
      handleStorage.withUnsafeMutableBufferPointer { handles in
        var writer = unsafe ServiceWireWriter(into: output, handles: handles)
        let ok = writer.writeHandle(0xabc) && writer.writeHandle(nil)
        return (ok, writer.finish(), writer.handleCount)
      }
    }
    XCTAssertEqual(encoded.0, true)
    XCTAssertEqual(encoded.1, 8)
    XCTAssertEqual(encoded.2, 1)
    XCTAssertEqual(handleStorage[0], 0xabc)
    XCTAssertEqual(Array(bytes), [0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff])

    var rejectedStorage = [UInt64](repeating: 0, count: 1)
    let rejected = bytes.withUnsafeMutableBytes { output in
      rejectedStorage.withUnsafeMutableBufferPointer { handles in
        var writer = unsafe ServiceWireWriter(into: output, handles: handles)
        return writer.writeHandle(0)
      }
    }
    XCTAssertFalse(rejected)
  }

  func testOrdinalDerivationMatchesTheWireContractsWorkedNames() {
    func ordinal(_ service: String, _ method: String) -> UInt64 {
      Array(service.utf8).withUnsafeBytes { serviceBytes in
        Array(method.utf8).withUnsafeBytes { methodBytes in
          unsafe serviceWireOrdinal(service: serviceBytes, method: methodBytes)
        }
      }
    }
    XCTAssertEqual(ordinal("", ""), 0xaf63_a24c_8601_89fe)
    XCTAssertEqual(ordinal("a", "b"), 0xe620_c319_0468_cf61)
    XCTAssertEqual(ordinal("tessera.resolver", "resolve"), 0x83b6_bd0c_75f9_51a5)
    XCTAssertEqual(ordinal("tessera.resolver", "addressesChanged"), 0x25e5_f356_5bf8_5acb)
    // The separator is part of the wire spelling: different declarations do
    // not share an ordinal merely because their service and method names have
    // the same total length.
    XCTAssertNotEqual(ordinal("a", "bc"), ordinal("ab", "c"))
  }

  func testProtocolVersionCompositionUsesCanonicalCalVerShape() {
    XCTAssertEqual(serviceWireProtocolVersion(year: 2026, month: 10), 202610)
    XCTAssertEqual(serviceWireProtocolVersion(year: 2026, month: 1), 202601)
    XCTAssertNil(serviceWireProtocolVersion(year: 2026, month: 0))
    XCTAssertNil(serviceWireProtocolVersion(year: 2026, month: 13))
    XCTAssertEqual(serviceWireProtocolVersionParts(202610)?.year, 2026)
    XCTAssertEqual(serviceWireProtocolVersionParts(202610)?.month, 10)
    XCTAssertNil(serviceWireProtocolVersionParts(202600))
    XCTAssertNil(serviceWireProtocolVersionParts(202613))
  }

  func testSignedScalarsRoundTripInTwoComplementWireOrder() {
    var bytes = [UInt8](repeating: 0, count: 32)
    let encoded = bytes.withUnsafeMutableBytes { output -> (Bool, Int?) in
      var writer = unsafe ServiceWireWriter(into: output)
      let ok = writer.writeInt8(-2)
        && writer.writeInt16(-0x1234)
        && writer.writeInt32(-0x1234_5678)
        && writer.writeInt64(-0x0102_0304_0506_0708)
      return (ok, writer.finish())
    }
    XCTAssertEqual(encoded.0, true)
    XCTAssertEqual(encoded.1, 16)
    XCTAssertEqual(Array(bytes[0..<16]), [
      0xfe, 0, 0xcc, 0xed, 0x88, 0xa9, 0xcb, 0xed,
      0xf8, 0xf8, 0xf9, 0xfa, 0xfb, 0xfc, 0xfd, 0xfe,
    ])
    let decoded = bytes[0..<16].withUnsafeBytes { input -> (Int8, Int16, Int32, Int64, Bool)? in
      var reader = unsafe ServiceWireReader(reading: input)
      guard let byte = reader.readInt8(), let short = reader.readInt16(),
        let word = reader.readInt32(), let wide = reader.readInt64()
      else { return nil }
      return (byte, short, word, wide, reader.finish())
    }
    XCTAssertEqual(decoded?.0, -2)
    XCTAssertEqual(decoded?.1, -0x1234)
    XCTAssertEqual(decoded?.2, -0x1234_5678)
    XCTAssertEqual(decoded?.3, -0x0102_0304_0506_0708)
    XCTAssertEqual(decoded?.4, true)
  }

  func testStructuredErrorBodyRoundTripsOnlyWhenExact() {
    let exact = ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0)
    var bytes = [UInt8](repeating: 0, count: 16)
    let wrote = bytes.withUnsafeMutableBytes { output in
      var writer = unsafe ServiceWireWriter(into: output)
      return writer.writeError(exact) && writer.position == 16
    }
    XCTAssertTrue(wrote)
    let decoded = bytes.withUnsafeBytes { input -> ServiceWireError? in
      var reader = unsafe ServiceWireReader(reading: input)
      return reader.readError()
    }
    XCTAssertEqual(decoded, exact)

    let inexact = ServiceWireError(code: 24, subsystem: 2, flags: 0, detail: 0)
    let wroteInexact = bytes.withUnsafeMutableBytes { output in
      var writer = unsafe ServiceWireWriter(into: output)
      return writer.writeError(inexact)
    }
    XCTAssertFalse(wroteInexact)
  }

  private func measureCodecOperations(_ operations: UInt64) -> UInt64 {
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    defer { storage.deallocate() }
    var checksum: UInt64 = 0
    var failures: UInt64 = 0
    let serviceName = Array("tessera.resolver".utf8)
    let methodName = Array("resolve".utf8)
    let start = Self.nanoseconds()
    for operation in 0..<operations {
      let derivedOrdinal = serviceName.withUnsafeBytes { serviceBytes in
        methodName.withUnsafeBytes { methodBytes in
          unsafe serviceWireOrdinal(service: serviceBytes, method: methodBytes)
        }
      }
      var writer = unsafe ServiceWireWriter(into: storage)
      let ordinal = UInt64(truncatingIfNeeded: operation)
      let encoded = writer.writeUInt32(UInt32(truncatingIfNeeded: operation))
        && writer.writeUInt64(ordinal)
        && writer.writeBool(operation & 1 == 0)
        && writer.writeOptionalPresence(false)
      let input = unsafe UnsafeRawBufferPointer(start: storage.baseAddress, count: storage.count)
      var reader = unsafe ServiceWireReader(reading: input)
      let word = reader.readUInt32()
      let wide = reader.readUInt64()
      let boolean = reader.readBool()
      let absent = reader.readOptionalPresence()
      if !encoded || word != UInt32(truncatingIfNeeded: operation) || wide != ordinal
        || boolean != (operation & 1 == 0) || absent != false
      { failures &+= 1 }
      checksum &+= UInt64(word ?? 0) &+ (wide ?? 0) &+ (derivedOrdinal & 1)
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(failures, 0)
    XCTAssertNotEqual(checksum, 0)
    return elapsed / operations
  }

  func testCodecCostIsFlatInCompletedOperationHistory() {
    let small = measureCodecOperations(512)
    let large = measureCodecOperations(32_768)
    print("service wire codec: \(small) ns/operation over 512, \(large) over 32,768")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 1_000),
      "fixed-width codec cost grew with completed operation history")
  }
}
