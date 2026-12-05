import ModelBoard
import Testing

@Suite("Model catalog lookup")
struct ModelCatalogTests {
  @Test func identityLookupKeepsCatalogOrder() {
    let mismatches = ModelCatalog.all.filter { model in
      ModelCatalog.models(for: model.identity) != ModelCatalog.all.filter { $0.identity == model.identity }
    }
    #expect(mismatches.isEmpty)
  }

  @Test func endpointModelLookupKeepsTheFirstCatalogMatch() {
    let mismatches = ModelCatalog.all.flatMap { model in
      model.remoteIDs.compactMap { remoteID -> String? in
        let expected = ModelCatalog.all.first { candidate in
          candidate.remoteIDs.contains { $0.service == remoteID.service && $0.id == remoteID.id }
        }
        return ModelCatalog.model(service: remoteID.service, id: remoteID.id) == expected
          ? nil
          : "\(remoteID.service.rawValue)/\(remoteID.id)"
      }
    }
    #expect(mismatches.isEmpty)
  }

  @Test func endpointLookupKeepsTheFirstDeclaredEndpoint() {
    let mismatches = ModelCatalog.remoteIDs.compactMap { remoteID -> String? in
      let expected = ModelCatalog.remoteIDs.first {
        $0.service == remoteID.service && $0.id == remoteID.id
      }
      return ModelCatalog.remoteID(service: remoteID.service, id: remoteID.id) == expected
        ? nil
        : "\(remoteID.service.rawValue)/\(remoteID.id)"
    }
    #expect(mismatches.isEmpty)
  }

  @Test func unknownEndpointAndIdentityLookupsAnswerNilOrEmpty() {
    let identity = ModelIdentity(provider: .custom, family: .custom, version: "not-in-the-catalog")
    #expect(
      ModelCatalog.models(for: identity).isEmpty
        && ModelCatalog.model(for: identity) == nil
        && ModelCatalog.model(service: .custom, id: "not-in-the-catalog") == nil
        && ModelCatalog.remoteID(service: .custom, id: "not-in-the-catalog") == nil
    )
  }
}
