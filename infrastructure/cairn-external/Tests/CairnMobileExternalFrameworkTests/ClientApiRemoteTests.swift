import CairnAPIExternalFramework
import CairnMobileExternalFramework
import Foundation
import Testing

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Answers requests with the server's JSON shapes and keeps every request.
actor RecordingTransport: ClientTransport {
  private(set) var requests: [URLRequest] = []
  private let answer: @Sendable (URLComponents) -> (Int, JSONValue)

  init(answer: @escaping @Sendable (URLComponents) -> (Int, JSONValue)) {
    self.answer = answer
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw ClientError("the test transport got a request without a URL") }
    let (status, body) = answer(components)
    guard let answered = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
      return (try body.encoded(), response)
    }
    return (try body.encoded(), answered)
  }

  func queries() -> [[String: String]] {
    requests.compactMap { request in
      request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }.map { components in
        Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
      }
    }
  }
}

@Suite("the client remote")
struct ClientApiRemoteTests {
  private func remote(_ transport: RecordingTransport) throws -> ClientApiRemote {
    try ClientApiRemote(server: "http://cairn.test", token: "good", transport: transport)
  }

  @Test func aFolderPageAsksForItsPageAndReadsTheCursor() async throws {
    let transport = RecordingTransport { _ in
      (
        200,
        json([
          "sequence": .number(41), "path": .string("src"), "id": .string(""),
          "entries": .array([
            json(["name": .string("a.swift"), "kind": .string("file"), "size": .number(12), "executable": .bool(false)]),
            json(["name": .string("lib"), "kind": .string("dir"), "size": .null, "executable": .bool(false)]),
          ]),
          "next": .string("lib"),
        ])
      )
    }
    let page = try await remote(transport).folder("src", in: "tessera", at: 41, after: "Z", limit: 2)
    #expect(page.entries.map(\.kind) == [.file, .folder])
    #expect(page.next == "lib")
    #expect(page.sequence == 41)
    let query = await transport.queries().first
    #expect(query?["path"] == "src")
    #expect(query?["at"] == "41")
    #expect(query?["after"] == "Z")
    #expect(query?["limit"] == "2")
  }

  @Test func historyContinuesBelowAFullPagesOldestEntry() async throws {
    let transport = RecordingTransport { components in
      let before = components.queryItems?.first { $0.name == "before" }?.value.flatMap { UInt64($0) } ?? 4
      let entries = (0..<2).compactMap { offset -> JSONValue? in
        let sequence = Int(before) - 1 - offset
        guard sequence >= 1 else { return nil }
        return json([
          "sequence": .number(Double(sequence)), "changeset": .number(Double(sequence)), "title": .string("t"),
          "author": .string("ada"), "approvers": .array([]), "paths": .array([.string("a")]),
          "at": .number(10), "landing": .string("direct"),
        ])
      }
      return (200, json(["items": .array(entries)]))
    }
    let client = try remote(transport)
    let first = try await client.history(of: "tessera", before: nil, limit: 2)
    #expect(first.items.map(\.sequence) == [3, 2])
    #expect(first.next == 2)
    let second = try await client.history(of: "tessera", before: first.next, limit: 2)
    #expect(second.items.map(\.sequence) == [1])
    #expect(second.next == nil)
  }

  @Test func activeRequestsContinueAfterAndLandedOnesBefore() async throws {
    let transport = RecordingTransport { _ in (200, json(["items": .array([]), "next": .null])) }
    let client = try remote(transport)
    _ = try await client.changesets(in: "tessera", filter: .review, cursor: 10, limit: 5)
    _ = try await client.changesets(in: "tessera", filter: .landed, cursor: 10, limit: 5)
    let queries = await transport.queries()
    #expect(queries[0]["state"] == "review")
    #expect(queries[0]["after"] == "10")
    #expect(queries[1]["state"] == "landed")
    #expect(queries[1]["before"] == "10")
  }

  @Test func anApprovalNamesTheRevisionItApproves() async throws {
    let transport = RecordingTransport { _ in
      (
        200,
        json([
          "changeset": json([
            "id": .number(7), "title": .string("t"), "author": .string("ada"), "state": .string("landed"),
            "revisions": .number(2), "createdAt": .number(1), "updatedAt": .number(2), "landedAs": .number(90),
          ]),
          "landed": .array([
            json(["changeset": .number(7), "title": .string("t"), "result": .string("landed"), "sequence": .number(90)])
          ]),
          "notices": .array([]),
        ])
      )
    }
    let result = try await remote(transport).approve(7, in: "tessera", revision: 2)
    #expect(result.landings.first?.result == .landed(sequence: 90))
    let body = await transport.requests.first?.httpBody ?? Data()
    let sent = try JSONDecoder().decode(JSONValue.self, from: body)
    #expect(sent["revision"]?.unsignedInteger == 2)
  }

  @Test func aRefusedTokenReadsAsASignInProblem() async throws {
    let transport = RecordingTransport { _ in
      (401, json(["error": json(["status": .number(401), "message": .string("authentication required")])]))
    }
    do {
      _ = try await remote(transport).account()
      Issue.record("a refused token signed in")
    } catch {
      #expect(CairnProblem("sign in", error).isSignInRefused)
    }
  }

  @Test func patchLinesCarryTheirNumbersOnEachSide() {
    let patch = Patch(unified: "@@ -3,3 +3,3 @@\n keep\n-old\n+new\n keep2\n\\ No newline at end of file")
    #expect(patch.lines.map(\.kind) == [.hunk, .context, .removed, .added, .context, .note])
    #expect(patch.lines[1].oldNumber == 3 && patch.lines[1].newNumber == 3)
    #expect(patch.lines[2].oldNumber == 4 && patch.lines[2].newNumber == nil)
    #expect(patch.lines[3].newNumber == 4 && patch.lines[3].oldNumber == nil)
    #expect(patch.lines[4].oldNumber == 5 && patch.lines[4].newNumber == 5)
  }
}
