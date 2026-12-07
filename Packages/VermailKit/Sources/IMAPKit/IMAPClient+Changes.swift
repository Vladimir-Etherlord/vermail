import Foundation
import MailCore

extension IMAPClient {
    public func appendMessage(_ data: Data, to mailbox: RemoteMailbox) async throws -> RemoteMessageRef? {
        try await ensureAuthenticated()
        try await loadCapabilities()
        guard capabilities.contains("UIDPLUS") else {
            throw IMAPError.appendUIDUnavailable
        }
        let name = IMAPParser.canonicalMailbox(mailbox.name)
        let tag = makeTag()
        try await connection.writeLine("\(tag) APPEND \(IMAPParser.quote(name)) {\(data.count)}")
        _ = try await readContinuation(tag: tag)
        try await connection.write(data, sensitive: false)
        try await connection.write(Data("\r\n".utf8), sensitive: false)
        let reply = try await readReply(tag: tag)
        let texts = [reply.statusText] + reply.lines.map(\.text)
        guard let appended = texts.compactMap({ IMAPParser.appendUID(in: $0) }).first else {
            return nil
        }
        let key = IMAPMessageKey(mailbox: name, uidValidity: appended.uidValidity, uid: appended.uid)
        return RemoteMessageRef(uid: key.storageValue, size: data.count, isRead: true)
    }

    public func setRead(_ isRead: Bool, refs: [RemoteMessageRef]) async throws {
        if refs.isEmpty {
            return
        }
        try await ensureAuthenticated()
        let groups = Dictionary(grouping: refs) { IMAPMessageKey.parse($0.uid)?.mailbox ?? "" }
        for (mailbox, group) in groups {
            try await storeSeen(isRead, refs: group, mailbox: mailbox)
        }
    }

    public func moveMessages(
        _ refs: [RemoteMessageRef],
        to mailbox: RemoteMailbox
    ) async throws -> [RemoteMessageMove] {
        if refs.isEmpty {
            return []
        }
        try await ensureAuthenticated()
        try await loadCapabilities()
        let groups = Dictionary(grouping: refs) { IMAPMessageKey.parse($0.uid)?.mailbox ?? "" }
        var moved: [RemoteMessageMove] = []
        for (source, group) in groups {
            let changes = try await move(group, from: source, to: mailbox)
            moved.append(contentsOf: changes)
        }
        return moved
    }

    func storeSeen(_ isRead: Bool, refs: [RemoteMessageRef], mailbox: String) async throws {
        guard !mailbox.isEmpty else { throw IMAPError.messageNotFound(refs[0].uid) }
        let keys = try refs.map { ref -> IMAPMessageKey in
            guard let key = IMAPMessageKey.parse(ref.uid) else {
                throw IMAPError.messageNotFound(ref.uid)
            }
            return key
        }
        guard let first = keys.first else { return }
        try await selectAndValidate(first)
        guard keys.allSatisfy({ $0.mailbox == first.mailbox && $0.uidValidity == first.uidValidity }) else {
            throw IMAPError.invalidResponse("mixed mailbox identity")
        }
        let uids = keys.map(\.uid)
        let verb = isRead ? "+FLAGS.SILENT" : "-FLAGS.SILENT"
        var start = 0
        while start < uids.count {
            let end = min(start + 50, uids.count)
            let set = uids[start ..< end].joined(separator: ",")
            _ = try await send("UID STORE \(set) \(verb) (\\Seen)")
            start = end
        }
    }

    func move(
        _ refs: [RemoteMessageRef],
        from mailbox: String,
        to destination: RemoteMailbox
    ) async throws -> [RemoteMessageMove] {
        guard !mailbox.isEmpty else { throw IMAPError.messageNotFound(refs[0].uid) }
        let destinationName = IMAPParser.canonicalMailbox(destination.name)
        var moved: [RemoteMessageMove] = []
        for ref in refs {
            guard let key = IMAPMessageKey.parse(ref.uid) else { throw IMAPError.messageNotFound(ref.uid) }
            let change = try await moveOne(key, to: destinationName)
            moved.append(RemoteMessageMove(sourceUID: ref.uid, destinationUID: change))
        }
        return moved
    }

    func moveOne(_ key: IMAPMessageKey, to destinationName: String) async throws -> String {
        try await selectAndValidate(key)
        let quoted = IMAPParser.quote(destinationName)
        let reply: IMAPReply
        if capabilities.contains("MOVE") {
            reply = try await send("UID MOVE \(key.uid) \(quoted)")
        } else {
            guard capabilities.contains("UIDPLUS") else {
                throw IMAPError.safeExpungeUnavailable
            }
            reply = try await send("UID COPY \(key.uid) \(quoted)")
            try await expunge([key.uid])
        }
        guard let copied = copyResult(in: reply), let newUID = copied.destination.first else {
            throw IMAPError.invalidResponse(reply.statusText)
        }
        let stored = IMAPMessageKey(mailbox: destinationName, uidValidity: copied.uidValidity, uid: newUID)
        return stored.storageValue
    }

    func copyResult(in reply: IMAPReply) -> IMAPCopyResult? {
        if let parsed = IMAPParser.copyUID(in: reply.statusText) {
            return parsed
        }
        return reply.lines.compactMap { IMAPParser.copyUID(in: $0.text) }.first
    }
}
