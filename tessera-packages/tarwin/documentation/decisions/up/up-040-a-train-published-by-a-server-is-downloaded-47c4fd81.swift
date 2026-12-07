import DocKit

/// DocKit conversion of `UP-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-040 — A train published by a server is downloaded over HTTP/1.1 range requests.", path: "tarwin/decisions/up/up-040-a-train-published-by-a-server-is-downloaded-47c4fd81")
enum DecisionUP040ATrainPublishedByAServer47C4FD81 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train published by a server is downloaded over HTTP/1.1 range requests. `HttpTrainSource` is a `TrainTransport` over a `TrainConnection` (open, send, receive, close: a byte stream the update service supplies over LibTessera's stream endpoints, plain or inside a secure channel). The five objects of a train for a slot are under one path prefix the caller names, with the names a carried train has (UP-036): `TRAIN-A.MAN`, `TRAIN-A.SIG`, `BOOT-A.TIR`, `BOOT-A.SIG` and the delta or whole image `IMAGE-A.TDL` (`-B` for the other slot); which prefix holds which train, and the delta from which base, is the publisher's layout. Each read is one `GET` with `Range: bytes=first-last` for exactly the bytes asked for and `Accept-Encoding: identity`, on a connection kept between reads; a kept connection the server had closed is replaced once without reporting an interruption. `206` delivers the body only when `Content-Range` starts at the offset asked for, agrees with `Content-Length` and fits the read; `416`, `404` and `410` are the object's end (an absent object ends at offset zero, which the download refuses as truncated); `200` from a server without ranges is taken only when the whole object fits a read that starts at offset zero, and past the object's end is its end; a transfer or content coding, a head that does not fit the scratch memory, any other status and a lost connection deliver nothing and are an interruption the download resumes from, with the reason in `lastFailure`. A connection that breaks inside a body delivers the bytes that arrived. The host and prefix are refused at construction when they hold a space, a control byte or a byte outside ASCII. The source allocates nothing: the request and the response head use caller-provided scratch memory (at least 1024 bytes), and a body is received straight into the download's staging memory. Redirects are not followed and no secure channel is implemented here.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1 says the update service downloads a train and names no protocol; until now the only `TrainTransport` was carried media, so 'downloads' had no network source. Range requests against immutable objects are what any file server or content network serves, need no server-side logic, and give the resumable download of UP-023 its offsets directly, so an interrupted transfer costs nothing twice. The transport needs no trust: the manifest is signed and every other byte is held to its digests, so the checks here only keep bytes of another range from being staged and a server without ranges from costing the whole object for each read. Refusing unusual bytes in the two texts keeps a configured name from adding fields to the request. Confidentiality of which train a device fetches is the connection's concern, which is why the stream is a protocol rather than a socket.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2126, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
