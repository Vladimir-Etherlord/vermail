import AppKit
import MailCore
import MailStorage
import MIMEKit
import SwiftUI

struct MessageRowView: View {
    let message: StoredMessage
    let accountColor: Color?
    var showAvatar: Bool = true
    var showPreview: Bool = true

    /// A newly inserted list row keeps the table's one-line height and clips the subject.
    static func minimumHeight(showsPreview: Bool) -> CGFloat {
        showsPreview ? 72 : 48
    }

    var body: some View {
        row
            .frame(
                maxWidth: .infinity,
                minHeight: Self.minimumHeight(showsPreview: showPreview),
                alignment: .topLeading
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, accountColor == nil ? 0 : 14)
            .overlay(alignment: .leading) {
                if let accountColor {
                    accountColor
                        .frame(width: Self.separatorWidth)
                        .allowsHitTesting(false)
                }
            }
    }

    /// One pixel, the same weight as a separator.
    private static var separatorWidth: CGFloat {
        1 / (NSScreen.main?.backingScaleFactor ?? 2)
    }

    @ViewBuilder
    private var row: some View {
        let sender = SenderDisplay(raw: message.fromAddress.map(MIME.decodedHeader))

        HStack(alignment: .top, spacing: 10) {
            if showAvatar {
                HStack(alignment: .top, spacing: 8) {
                    unreadDot
                    avatar(sender)
                }
            } else {
                unreadDot
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: sender.name)
                        .font(.headline)
                        .fontWeight(message.isRead ? .regular : .semibold)
                        .lineLimit(1)

                    Spacer()

                    if let receivedAt = message.receivedAt {
                        Text(verbatim: receivedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 4) {
                    if let subject = message.subject.map(MIME.decodedHeader), !subject.isEmpty {
                        Text(verbatim: subject)
                            .font(.subheadline)
                            .fontWeight(message.isRead ? .regular : .medium)
                            .lineLimit(1)
                    } else {
                        Text("(No Subject)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if message.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                let preview = MessageMetadataExtractor.previewText(MIME.decodedHeader(message.snippet ?? ""))
                if showPreview, !preview.isEmpty {
                    Text(verbatim: preview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// Reserved for every row so read and unread avatars stay in the same place.
    private var unreadDot: some View {
        Circle()
            .fill(message.isRead ? Color.clear : Color.accentColor)
            .frame(width: 8, height: 8)
            .padding(.top, 4)
    }

    private func avatar(_ sender: SenderDisplay) -> some View {
        Circle()
            .fill(sender.avatarColor.gradient)
            .frame(width: 34, height: 34)
            .overlay {
                Text(verbatim: sender.initials)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
    }
}

struct SenderDisplay {
    let name: String
    let email: String
    let initials: String
    let avatarColor: Color

    private static let palette: [Color] = [
        .blue, .indigo, .purple, .pink, .orange, .teal, .green, .cyan,
    ]

    init(raw: String?) {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "<"),
           let end = trimmed[start...].firstIndex(of: ">")
        {
            let displayPart = trimmed[..<start]
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            let emailPart = String(trimmed[trimmed.index(after: start) ..< end])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            email = emailPart.isEmpty ? trimmed : emailPart
            name = displayPart.isEmpty ? email : displayPart
        } else {
            email = trimmed
            name = trimmed.isEmpty ? "?" : trimmed
        }

        let words = name
            .split { !$0.isLetter && !$0.isNumber }
            .prefix(2)
        let letters = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        initials = letters.isEmpty ? "?" : letters

        let hash = email.lowercased().utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        avatarColor = Self.palette[abs(hash) % Self.palette.count]
    }
}
