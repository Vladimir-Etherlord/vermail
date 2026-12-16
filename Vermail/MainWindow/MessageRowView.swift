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
        showsPreview ? 80 : 56
    }

    var body: some View {
        row
            .frame(
                maxWidth: .infinity,
                minHeight: Self.minimumHeight(showsPreview: showPreview),
                alignment: .topLeading
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, accountColor == nil ? 0 : 6)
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
                avatar(sender)
            } else if !message.isRead {
                unreadDot
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: sender.name)
                        .font(.system(size: 14))
                        .fontWeight(message.isRead ? .regular : .semibold)
                        .lineLimit(1)

                    Spacer()

                    if let receivedAt = message.receivedAt {
                        Text(verbatim: receivedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 4) {
                    if let subject = message.subject.map(MIME.decodedHeader), !subject.isEmpty {
                        Text(verbatim: subject)
                            .font(.system(size: 13, weight: .bold))
                            .lineLimit(1)
                    } else {
                        Text("(No Subject)")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if message.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }

                let preview = MessageMetadataExtractor.previewText(MIME.decodedHeader(message.snippet ?? ""))
                if showPreview, !preview.isEmpty {
                    Text(verbatim: preview)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var unreadDot: some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: 9, height: 9)
    }

    private func avatar(_ sender: SenderDisplay) -> some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(sender.avatarColor.gradient)
                .frame(width: 36, height: 36)
                .overlay {
                    Text(verbatim: sender.initials)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }

            if !message.isRead {
                unreadDot
                    .offset(x: -3, y: -2)
            }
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
