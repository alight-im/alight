import DocKit

/// Conceptual guide to presence, interaction tokens, grants and pickers.
@DocPage(title: "LibTessera grants and presence", path: "tarwin/libtessera/grants-presence")
enum LibTesseraGrantsPresenceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Presence is the structural boundary between an application that may interact with a person and every helper process that may not. The main process receives exactly one Presence handle at startup. It cannot be duplicated or transferred, so a child, daemon, extension or command-line tool cannot acquire interactive authority by receiving a copy. Every prompt-carrying operation names that handle and a fresh hardware-originated interaction token.
        """#)

        DocText(#"""
        LibTessera does not decide whether the token is genuine, unspent, unexpired or attached to a front-facing surface. MosaicDisplay and the Presence service own those facts. The native library's role is narrower: preserve the exact records, handles, process identity, completion port and key across one kernel entry, and refuse only malformed local shapes before that entry.
        """#)

        DocText("Interaction proof").docHeading(1).tocID("interaction-proof")

        DocText(#"""
        `InteractionToken` is a fixed 32-byte record: a 128-bit unguessable identifier, the surface that received the hardware input, and the Boottime issue instant. It is proof of causality, not authority by itself. The Presence service verifies it with the display system before presenting trusted UI, spends it so one input cannot authorize a cascade of unrelated prompts, and rejects it when the surface is no longer front-facing.
        """#)

        DocText(#"""
        LibTessera copies the token by pointer into the kernel boundary in the same entry as a synchronous request. A ring request names caller-pinned token storage instead, because publication and kernel consumption are separate moments. In both forms the library does not inspect freshness, bind it to an application, or mint one. Software-synthesized input carries no token, and no client-side convenience API can manufacture one; that absence is the security mechanism.
        """#)

        DocText("Picker modes and flags").docHeading(1).tocID("picker-modes-and-flags")

        DocText(#"""
        `PickerMode` follows the section 14.2 wire enumeration exactly: open one file, open multiple files, open one directory, open multiple directories, save a file, or save into a directory. `openDirectories` is mode 3 and, like the other multi-selection modes, produces a Selection virtual directory whose entries are the chosen items. Save modes constrain creation to the selected destination rather than granting ambient access around it.
        """#)

        DocText(#"""
        `PickerFlags` names the two defined request flags: `allowSubtree`, which requests Traverse below a chosen directory, and `showHidden`, which asks the trusted UI to show hidden entries. Every other bit is reserved in version one. LibTessera refuses reserved bits before entering the kernel because they are integer-shaped local input that can never produce defined behavior. They are not opaque forward-extension payload.
        """#)

        DocText(#"""
        The 96-byte `PickerOptions` record carries requested rights, lifetime, flags, optional brokered process, optional starting location, suggested name, allowed-kind list and title. Its final sixteen bytes are reserved wire space. The kernel copies the record and its referenced spans at entry; after the method returns, the caller's storage need not remain pinned for the asynchronous user decision. LibTessera first refuses local shapes no version-one request can carry: empty or reserved rights bits, text over the 4,096-byte Presence transport bound, a nonzero text length with no address, or malformed UTF-8. In a save mode a nonempty suggested name is additionally validated as exactly one namespace component, so separators, dot components, control bytes and overlong names fail with the same path errors a namespace call would report. It does not parse the kind-list grammar or sanitize the title; those are trusted-picker policy.
        """#)

        DocText(#"""
        The ring form of the same operations changes only the lifetime rule, never the authority rule. Publication is not the kernel entry at which Presence can copy the token, options or referenced text, so the caller-owned token record, picker storage and wide-call argument tail remain valid and unchanged until the operation's completion. Grant list and info output buffers follow the same completion lifetime. Rights, entitlement, object type, token authenticity and brokering admission are still decided only when the kernel and Presence consume the request.
        """#)

        DocText("Grant lifetime and records").docHeading(1).tocID("grant-lifetime")

        DocText(#"""
        A grant is a recorded user decision, not merely a Node handle. Its lifetime is once, session or persistent. Once grants end when the resulting Node closes; session grants end with the application session; persistent grants can later be restored by identifier without a second prompt because the user already made the decision. Release is voluntary revocation by the application, while Settings revocation is user authority observed through the grant state.
        """#)

        DocText(#"""
        `Grant.info` returns one strict wire-format grant record and `Grant.list` returns a vector of records. `GrantRecord(wire:)` validates exactly one complete record; `GrantRecordList` walks a vector lazily in caller-owned bytes. The strict walk checks variable lengths, canonical optional presence, enumeration values, UTF-8 scope text and exact termination without copying or allocating. Borrowed scope text remains valid only as long as the output buffer the completion wrote.
        """#)

        DocText("Child brokering").docHeading(1).tocID("child-brokering")

        DocText(#"""
        When `forProcess` is present, the main process is brokering authority for a child rather than lending its own handle. The kernel must prove that the caller manages that process in its own job tree. On approval the resulting Node is delivered to the child through the System channel's grant-delivered event, while the requester's completion carries the request identifier and a zero result handle. This byte flow is the isolation property: the broker never possesses the child's object.
        """#)

        DocText(#"""
        The same presence-plus-token discipline covers authorization prompts and Settings redirection. A capability or setting name must fit the Presence transport's 1...4,096-byte shape and authorization parameters must fit the 64 KiB wire-format message bound. Those are transport shapes, not policy: LibTessera does not invent a local registry of capabilities, parameter schemas or settings because that policy belongs to the services that enforce them.
        """#)

        DocText("Evidence expectations").docHeading(1).tocID("evidence")

        DocText(#"""
        Presence tests should use the production kernel boundary rather than a byte-level mock alone: exact mode and flag propagation, token copying, brokered-process validation, wrong object types, missing Grant rights, invalid completion ports, reserved flag refusal without kernel entry, strict grant-record decoding, malformed enumerants and malformed UTF-8. Ring coverage additionally proves the namespace-one call numbers, exact operand and tail order, canonical token and picker storage, and that malformed shapes publish no record. Scale-sensitive record walking must remain linear in the records actually consumed, with lookup and decoding never scanning unrelated grants.
        """#)
    }
}
