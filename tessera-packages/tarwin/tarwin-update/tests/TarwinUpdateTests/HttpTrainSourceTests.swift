import TarwinBoot
import TarwinUpdate
import Testing

/// An HTTP/1.1 server publishing one train's objects, as the connection a
/// source talks to. It answers what a file server answers (a range, the
/// whole object, no such range, no such object) and can misbehave in the
/// ways a network and an untrusted server do.
final class ModelTrainServer: TrainConnection {
  var objects: [String: [UInt8]] = [:]
  /// The edition last published.
  private(set) var edition = TrainEdition.wholeImage
  /// The most bytes one receive delivers.
  var piece = Int.max
  /// The server honours `Range`.
  var ranges = true
  /// The server closes the connection after this many responses without
  /// saying so, as an idle timeout does; nil for never.
  var silentCloseAfter: Int?
  /// Announce `Connection: close` and close after every response.
  var announcedClose = false
  /// Body bytes still served before the connection breaks; nil for never.
  var bodyBytesBeforeBreak: Int?
  /// Break again after this many more body bytes, each time.
  var breakEvery: Int?
  /// Answer every request with this status and no object.
  var status: Int?
  /// Report a range starting this many bytes after the one asked for, and
  /// serve its bytes.
  var rangeShift = 0
  /// Serve this many more bytes than the range asked for.
  var excess = 0
  /// Send the body in chunked transfer coding.
  var chunked = false
  /// When set, the complete length announced in `Content-Range`; text that
  /// does not parse as one makes the response malformed.
  var contentRangeTotal: String?
  /// Say `Content-Range` twice, as a malformed server does.
  var duplicateContentRange = false
  /// Refuse connections.
  var down = false
  /// Field names in lower case, with padding around values.
  var plainFields = true

  private(set) var opens = 0
  private(set) var requests: [(path: String, first: Int, last: Int)] = []
  /// Body bytes handed to the client, by path.
  private(set) var served: [String: Int] = [:]
  private var isOpen = false
  private var inbound: [UInt8] = []
  private var outbound: [UInt8] = []
  private var outboundBodyStart = 0
  private var outboundPath = ""
  private var sentAt = 0
  private var answered = 0
  private var closeWhenDrained = false

  init(_ fixture: TrainFixture, prefix: String = "/trains/next/") {
    publish(fixture, prefix: prefix)
  }

  /// Publish `fixture` as an edition of the train under `prefix`: where a
  /// source asks for the delta from the fixture's base, or at the prefix
  /// when the fixture carries a whole image. The boot set is at the prefix.
  func publish(_ fixture: TrainFixture, prefix: String = "/trains/next/") {
    edition =
      fixture.decoded.baseRoot.isZero ? .wholeImage : .delta(from: fixture.decoded.baseRoot)
    let slot = fixture.decoded.slot == .a ? "A" : "B"
    let base = fixture.decoded.baseRoot
    let hex = bytes(of: base).map { byte in
      let text = String(byte, radix: 16)
      return byte < 16 ? "0" + text : text
    }.joined()
    let edition = base.isZero ? prefix : "\(prefix)FROM-\(hex)/"
    objects["\(edition)TRAIN-\(slot).MAN"] = fixture.manifest
    objects["\(edition)TRAIN-\(slot).SIG"] = fixture.signature
    objects["\(prefix)BOOT-\(slot).TIR"] = fixture.bootSet
    objects["\(prefix)BOOT-\(slot).SIG"] = fixture.bootSetSignature
    objects["\(edition)IMAGE-\(slot).TDL"] = fixture.delta
  }

  func open() -> Bool {
    guard !down else { return false }
    opens += 1
    isOpen = true
    inbound = []
    outbound = []
    sentAt = 0
    answered = 0
    closeWhenDrained = false
    return true
  }

  func close() { isOpen = false }

  func send(_ bytes: UnsafeRawBufferPointer) -> Int? {
    guard isOpen else { return nil }
    if let limit = silentCloseAfter, answered >= limit {
      isOpen = false
      return nil
    }
    // Take the request a few bytes at a time, as a full send buffer does.
    let count = min(bytes.count, 97)
    inbound += bytes[0..<count]
    while let end = headEnd(inbound) {
      answer(String(decoding: inbound[0..<end], as: UTF8.self))
      inbound.removeFirst(end)
    }
    return count
  }

  private func headEnd(_ bytes: [UInt8]) -> Int? {
    guard bytes.count >= 4 else { return nil }
    for i in 0...(bytes.count - 4) where Array(bytes[i..<(i + 4)]) == [13, 10, 13, 10] {
      return i + 4
    }
    return nil
  }

  private func field(_ name: String, _ value: String) -> String {
    plainFields ? "\(name): \(value)\r\n" : "\(name.lowercased()):  \(value) \r\n"
  }

  private func answer(_ request: String) {
    let lines = request.components(separatedBy: "\r\n")
    let words = lines[0].split(separator: " ")
    let path = String(words[1])
    var first = 0
    var last = Int.max
    for line in lines.dropFirst() where line.hasPrefix("Range: bytes=") {
      let ends = line.dropFirst("Range: bytes=".count).split(separator: "-")
      first = Int(ends[0])!
      last = Int(ends[1])!
    }
    requests.append((path, first, last))
    answered += 1
    var head = ""
    var body: [UInt8] = []
    if let status {
      head = "HTTP/1.1 \(status) Unavailable\r\n" + field("Content-Length", "0")
    } else if let object = objects[path] {
      if !ranges {
        head = "HTTP/1.1 200 OK\r\n"
        body = object
      } else if first + rangeShift >= object.count {
        body = Array("no such range".utf8)
        head =
          "HTTP/1.1 416 Range Not Satisfiable\r\n"
          + field("Content-Range", "bytes */\(object.count)")
      } else {
        let from = first + rangeShift
        let to = min(last + rangeShift + excess, object.count - 1)
        body = Array(object[from...to])
        let total = contentRangeTotal ?? "\(object.count)"
        head = "HTTP/1.1 206 Partial Content\r\n" + field("Content-Range", "bytes \(from)-\(to)/\(total)")
        if duplicateContentRange { head += field("Content-Range", "bytes \(from)-\(to)/\(total)") }
      }
      if chunked {
        head += field("Transfer-Encoding", "chunked")
        body = Array("\(String(body.count, radix: 16))\r\n".utf8) + body + Array("\r\n0\r\n\r\n".utf8)
      } else {
        head += field("Content-Length", "\(body.count)")
      }
    } else {
      body = Array("not found".utf8)
      head = "HTTP/1.1 404 Not Found\r\n" + field("Content-Length", "\(body.count)")
    }
    head += field("Server", "model") + field("Accept-Ranges", "bytes")
    if announcedClose {
      head += field("Connection", "close")
      closeWhenDrained = true
    }
    head += "\r\n"
    outboundBodyStart = outbound.count - sentAt + head.utf8.count
    outbound = Array(outbound[sentAt...]) + Array(head.utf8) + body
    sentAt = 0
    outboundPath = objects[path] != nil && status == nil ? path : ""
  }

  func receive(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    guard isOpen else { return nil }
    if let limit = silentCloseAfter, answered >= limit, sentAt == outbound.count {
      isOpen = false
      return 0
    }
    var count = min(buffer.count, piece, outbound.count - sentAt)
    let bodyPart = max(0, sentAt + count - max(sentAt, outboundBodyStart))
    if let left = bodyBytesBeforeBreak, !outboundPath.isEmpty, bodyPart > 0 {
      if left == 0 {
        isOpen = false
        bodyBytesBeforeBreak = breakEvery
        return nil
      }
      if bodyPart > left { count -= bodyPart - left }
      bodyBytesBeforeBreak = left - min(left, bodyPart)
    }
    guard count > 0 else {
      isOpen = false
      return 0
    }
    for i in 0..<count { buffer[i] = outbound[sentAt + i] }
    let body = max(0, sentAt + count - max(sentAt, outboundBodyStart))
    if !outboundPath.isEmpty { served[outboundPath, default: 0] += body }
    sentAt += count
    if sentAt == outbound.count, closeWhenDrained { isOpen = false }
    return count
  }

  func servedBytes(_ suffix: String) -> Int {
    served.filter { $0.key.hasSuffix(suffix) }.reduce(0) { $0 + $1.value }
  }
}

/// A source over `server` whose texts and scratch memory live as long as it.
final class HttpSource {
  let host: UnsafeMutableRawBufferPointer
  let prefix: UnsafeMutableRawBufferPointer
  let scratch: UnsafeMutableRawBufferPointer
  var source: HttpTrainSource<ModelTrainServer>?

  init(
    _ server: ModelTrainServer, slot: BootSlot, host: String = "updates.example",
    prefix: String = "/trains/next/", scratch: Int = httpTrainScratchMinimum
  ) {
    self.host = .allocate(byteCount: host.utf8.count, alignment: 1)
    self.host.copyBytes(from: Array(host.utf8))
    self.prefix = .allocate(byteCount: prefix.utf8.count, alignment: 1)
    self.prefix.copyBytes(from: Array(prefix.utf8))
    self.scratch = .allocate(byteCount: scratch, alignment: 1)
    source = HttpTrainSource(
      connection: server, host: UnsafeRawBufferPointer(self.host),
      prefix: UnsafeRawBufferPointer(self.prefix), slot: slot, scratch: self.scratch)
    // Reads made directly are for the edition the server publishes; a
    // download says which one it wants itself.
    source?.ask(for: server.edition)
  }

  deinit {
    host.deallocate()
    prefix.deallocate()
    scratch.deallocate()
  }

  /// Read `count` bytes of `artifact` at `offset`: the bytes, or nil.
  func read(_ artifact: TrainArtifact, at offset: Int, count: Int) -> [UInt8]? {
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 1)
    defer { buffer.deallocate() }
    guard let got = source!.read(artifact, at: UInt64(offset), into: buffer) else { return nil }
    return Array(buffer[0..<got])
  }
}

@Suite struct HttpTrainSourceTests {
  func stagingSize(_ fixture: TrainFixture) -> Int {
    trainManifestBytes + trainSignatureCapacity + fixture.bootSet.count
      + fixture.bootSetSignature.count + fixture.delta.count
  }

  func download(
    _ fixture: TrainFixture, _ http: HttpSource, chunk: Int = 4096
  ) -> (step: TrainDownloadStep, staged: [TrainArtifact: [UInt8]]) {
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    let step = download.advance(
      transport: &http.source!, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
      chunk: chunk)
    var staged: [TrainArtifact: [UInt8]] = [:]
    for artifact in [TrainArtifact.manifest, .signature, .bootSet, .bootSetSignature, .delta] {
      staged[artifact] = Array(download.staged(artifact))
    }
    return (step, staged)
  }

  @Test(arguments: [(Int.max, true), (7, true), (1, false), (333, false)])
  func aTrainPublishedByAServerIsDownloadedWhole(piece: Int, plainFields: Bool) {
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    server.piece = piece
    server.plainFields = plainFields
    let http = HttpSource(server, slot: fixture.decoded.slot)
    let result = download(fixture, http)
    #expect(result.step == .complete)
    #expect(result.staged[.manifest] == fixture.manifest)
    #expect(result.staged[.signature] == fixture.signature)
    #expect(result.staged[.bootSet] == fixture.bootSet)
    #expect(result.staged[.bootSetSignature] == fixture.bootSetSignature)
    #expect(result.staged[.delta] == fixture.delta)
    // One connection carried every request, and no object byte was sent twice.
    #expect(server.opens == 1)
    #expect(server.servedBytes(".TDL") == fixture.delta.count)
    #expect(server.servedBytes(".TIR") == fixture.bootSet.count)
    #expect(server.requests.allSatisfy { $0.path.hasPrefix("/trains/next/") })
  }

  @Test func everyRangeOfAnObjectReadsAsTheObjectsBytes() {
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    server.piece = 61
    let http = HttpSource(server, slot: fixture.decoded.slot)
    let size = fixture.bootSet.count
    for (offset, count) in [(0, 1), (0, size), (1, size), (size - 1, 1), (size - 1, 500), (17, 300)] {
      let end = min(size, offset + count)
      #expect(http.read(.bootSet, at: offset, count: count) == Array(fixture.bootSet[offset..<end]))
    }
    // At and past its end an object has no more bytes, and the connection
    // goes on to serve the next read.
    #expect(http.read(.bootSet, at: size, count: 100) == [])
    #expect(http.read(.bootSet, at: size + 5000, count: 100) == [])
    #expect(http.read(.manifest, at: 0, count: 64) == Array(fixture.manifest[0..<64]))
    #expect(server.opens == 1)
  }

  @Test func aConnectionThatBreaksMidObjectCostsNoByteTwice() {
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    server.piece = 500
    let http = HttpSource(server, slot: fixture.decoded.slot)
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var interruptions = 0
    // The connection breaks after every 2500 bytes of object: sometimes
    // inside a range, whose start is then kept, sometimes before its first
    // byte, which interrupts the download.
    server.bodyBytesBeforeBreak = 2500
    server.breakEvery = 2500
    while true {
      let step = download.advance(
        transport: &http.source!, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
        chunk: 4096)
      if step == .complete { break }
      guard case .interrupted = step else {
        Issue.record("unexpected step \(step)")
        return
      }
      #expect(http.source!.lastFailure == .connectionLost)
      interruptions += 1
      guard interruptions < 10_000 else {
        Issue.record("no progress")
        return
      }
    }
    #expect(server.opens > fixture.delta.count / 2500)
    #expect(server.opens > interruptions + 1)
    #expect(Array(download.staged(.delta)) == fixture.delta)
    #expect(Array(download.staged(.bootSet)) == fixture.bootSet)
    #expect(server.servedBytes(".TDL") == fixture.delta.count)
    #expect(server.servedBytes(".TIR") == fixture.bootSet.count)
    #expect(server.servedBytes(".MAN") == fixture.manifest.count)
  }

  @Test func aServerThatClosesIdleOrAnnouncedConnectionsIsNotAnInterruption() {
    let fixture = makeFixture()
    for announced in [false, true] {
      let server = ModelTrainServer(fixture)
      if announced { server.announcedClose = true } else { server.silentCloseAfter = 2 }
      server.piece = 211
      let http = HttpSource(server, slot: fixture.decoded.slot)
      let result = download(fixture, http)
      #expect(result.step == .complete)
      #expect(result.staged[.delta] == fixture.delta)
      #expect(server.opens > 2)
      #expect(server.servedBytes(".TDL") == fixture.delta.count)
    }
  }

  @Test func aServerWithoutRangesServesSmallObjectsAndNeverTheSameLargeOneAgainAndAgain() {
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    server.ranges = false
    let http = HttpSource(server, slot: fixture.decoded.slot)
    // An object that fits one read is the range asked for, and ends there.
    #expect(http.read(.manifest, at: 0, count: 4096) == fixture.manifest)
    #expect(http.read(.manifest, at: fixture.manifest.count, count: 4096) == [])
    #expect(http.read(.signature, at: 0, count: trainSignatureCapacity) == fixture.signature)
    // A larger one is not delivered from the whole object: nothing of the
    // answer is taken as the range, at the start or further in.
    let sent = server.servedBytes(".TDL")
    #expect(http.read(.delta, at: 0, count: 512) == nil)
    #expect(http.source!.lastFailure == .rangeIgnored)
    #expect(http.read(.delta, at: 4096, count: 512) == nil)
    #expect(http.source!.lastFailure == .rangeIgnored)
    #expect(server.servedBytes(".TDL") - sent <= 2 * httpTrainScratchMinimum)
    let step = download(fixture, http).step
    guard case .interrupted(let artifact, let offset) = step else {
      Issue.record("unexpected step \(step)")
      return
    }
    #expect(offset == 0 && (artifact == .bootSet || artifact == .delta))
  }

  @Test func anObjectTheServerDoesNotHaveEndsTheTrain() {
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    let delta = server.objects.keys.first { $0.hasSuffix(".TDL") }!
    server.objects[delta] = nil
    let http = HttpSource(server, slot: fixture.decoded.slot)
    #expect(download(fixture, http).step == .refused(.truncated(.delta)))
    // Nothing is published for the other slot under this prefix.
    let other = HttpSource(ModelTrainServer(fixture), slot: fixture.running.slot)
    #expect(download(fixture, other).step == .refused(.truncated(.manifest)))
  }

  @Test func aServerErrorIsAnInterruptionTheDownloadResumesFrom() {
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    let http = HttpSource(server, slot: fixture.decoded.slot)
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    server.status = 503
    #expect(
      download.advance(
        transport: &http.source!, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
        chunk: 4096) == .interrupted(.manifest, offset: 0))
    #expect(http.source!.lastFailure == .status(503))
    server.status = nil
    server.down = true
    #expect(
      download.advance(
        transport: &http.source!, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
        chunk: 4096) == .interrupted(.manifest, offset: 0))
    #expect(http.source!.lastFailure == .unreachable)
    server.down = false
    #expect(
      download.advance(
        transport: &http.source!, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
        chunk: 4096) == .complete)
    #expect(http.source!.lastFailure == nil)
    #expect(Array(download.staged(.delta)) == fixture.delta)
  }

  @Test func bytesThatAreNotTheRangeAskedForAreNeverDelivered() {
    let fixture = makeFixture()
    // Another range than the one asked for.
    let shifted = ModelTrainServer(fixture)
    shifted.rangeShift = 8
    let first = HttpSource(shifted, slot: fixture.decoded.slot)
    #expect(first.read(.bootSet, at: 16, count: 64) == nil)
    #expect(first.source!.lastFailure == .rangeIgnored)
    // More than the read has room for.
    let long = ModelTrainServer(fixture)
    long.excess = 32
    let second = HttpSource(long, slot: fixture.decoded.slot)
    #expect(second.read(.bootSet, at: 16, count: 64) == nil)
    #expect(second.source!.lastFailure == .rangeIgnored)
    // A body in a transfer coding is not the object's bytes.
    let coded = ModelTrainServer(fixture)
    coded.chunked = true
    let third = HttpSource(coded, slot: fixture.decoded.slot)
    #expect(third.read(.bootSet, at: 16, count: 64) == nil)
    #expect(third.source!.lastFailure == .malformedResponse)
    // After each, the source works again once the server does.
    shifted.rangeShift = 0
    long.excess = 0
    coded.chunked = false
    for source in [first, second, third] {
      #expect(source.read(.bootSet, at: 16, count: 64) == Array(fixture.bootSet[16..<80]))
    }
  }

  @Test func aContentRangeWhoseLengthDoesNotEndTheFieldIsMalformed() {
    let fixture = makeFixture()
    for total in ["1", "79x", "", "*x"] {
      let server = ModelTrainServer(fixture)
      server.contentRangeTotal = total
      let http = HttpSource(server, slot: fixture.decoded.slot)
      #expect(http.read(.bootSet, at: 16, count: 64) == nil)
      #expect(http.source!.lastFailure == .malformedResponse)
    }
    // An unknown complete length is valid HTTP; the exact range still is.
    let unknown = ModelTrainServer(fixture)
    unknown.contentRangeTotal = "*"
    let http = HttpSource(unknown, slot: fixture.decoded.slot)
    #expect(http.read(.bootSet, at: 16, count: 64) == Array(fixture.bootSet[16..<80]))
  }

  @Test func aSecondContentRangeFieldIsMalformed() {
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    server.duplicateContentRange = true
    let http = HttpSource(server, slot: fixture.decoded.slot)
    #expect(http.read(.bootSet, at: 16, count: 64) == nil)
    #expect(http.source!.lastFailure == .malformedResponse)
  }

  @Test func aResponseHeadThatDoesNotFitTheScratchMemoryIsRefusedNotOverrun() {
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    let http = HttpSource(server, slot: fixture.decoded.slot)
    // Not HTTP at all: an endless line.
    server.objects = [:]
    let path = "/trains/next/BOOT-\(fixture.decoded.slot == .a ? "A" : "B").TIR"
    server.objects[path] = fixture.bootSet
    #expect(http.read(.bootSet, at: 0, count: 64) == Array(fixture.bootSet[0..<64]))
    final class Noise: TrainConnection {
      var given = 0
      func open() -> Bool { true }
      func send(_ bytes: UnsafeRawBufferPointer) -> Int? { bytes.count }
      func receive(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
        for i in 0..<buffer.count { buffer[i] = 0x41 }
        given += buffer.count
        return buffer.count
      }
      func close() {}
    }
    let noise = Noise()
    let host = Array("h".utf8)
    let prefix = Array("/".utf8)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 2048, alignment: 1)
    defer { scratch.deallocate() }
    host.withUnsafeBytes { host in
      prefix.withUnsafeBytes { prefix in
        var source = HttpTrainSource(
          connection: noise, host: host, prefix: prefix, slot: .a, scratch: scratch)!
        var out = [UInt8](repeating: 0, count: 64)
        let got = out.withUnsafeMutableBytes { source.read(.manifest, at: 0, into: $0) }
        #expect(got == nil)
        #expect(source.lastFailure == .malformedResponse)
        #expect(out.allSatisfy { $0 == 0 })
      }
    }
    // It stopped at the scratch memory's end.
    #expect(noise.given == 2048)
  }

  @Test func textsThatWouldAlterTheRequestAreRefused() {
    let fixture = makeFixture()
    let slot = fixture.decoded.slot
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot).source != nil)
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot, host: "a\r\nX: y").source == nil)
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot, host: "").source == nil)
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot, prefix: "/a b/").source == nil)
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot, prefix: "/a\r\n/").source == nil)
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot, prefix: "trains/").source == nil)
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot, prefix: "/trains").source == nil)
    // Scratch memory that cannot hold the request and a response head.
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot, scratch: 512).source == nil)
    let long = "/" + String(repeating: "p", count: 2000) + "/"
    #expect(HttpSource(ModelTrainServer(fixture), slot: slot, prefix: long, scratch: 2048).source == nil)
    let server = ModelTrainServer(fixture, prefix: long)
    let roomy = HttpSource(server, slot: slot, prefix: long, scratch: 4096)
    #expect(roomy.read(.manifest, at: 0, count: 32) == Array(fixture.manifest[0..<32]))
  }

  @Test func aTrainIsAskedForByTheRootTheInactiveSlotHolds() {
    // §29.1: the delta's objects are under the root's name, the boot set is
    // the train's.
    let fixture = makeFixture()
    let server = ModelTrainServer(fixture)
    let http = HttpSource(server, slot: fixture.decoded.slot)
    let result = download(fixture, http)
    #expect(result.step == .complete && result.staged[.delta] == fixture.delta)
    let hex = bytes(of: fixture.baseRoot).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }
      .joined()
    for request in server.requests {
      let ofTheTrain = request.path.hasSuffix(".TIR") || request.path.hasSuffix("BOOT-B.SIG")
      #expect(request.path.contains("/FROM-\(hex)/") == !ofTheTrain, "\(request.path)")
    }
  }

  @Test func theWholeImageIsTakenWhenTheServerHasNoDeltaFromThatRoot() {
    let whole = makeWholeImageFixture(slot: .b)
    let server = ModelTrainServer(whole)
    let http = HttpSource(server, slot: .b)
    // The slot holds the running train's image, which this train publishes
    // no delta from.
    let result = download(whole, http)
    #expect(result.step == .complete)
    #expect(result.staged[.manifest] == whole.manifest && result.staged[.delta] == whole.delta)
    #expect(server.requests.first!.path.contains("/FROM-"))
    #expect(server.requests.dropFirst().allSatisfy { !$0.path.contains("/FROM-") })
    #expect(server.servedBytes(".TDL") == whole.delta.count)
  }
}
