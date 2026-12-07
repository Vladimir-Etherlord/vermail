import Foundation
import Testing
@testable import MIMEKit

struct MIMETests {
    @Test func usesCRLFLineBreaks() {
        #expect(MIME.lineBreak == "\r\n")
    }

    @Test func parseRFC2047AndQuotedPrintableCP1251() throws {
        let raw = Data((
            "Subject: =?UTF-8?B?0J/RgNC40LLQtdGC?=\r\n" +
                "Content-Type: text/plain; charset=windows-1251\r\n" +
                "Content-Transfer-Encoding: quoted-printable\r\n" +
                "\r\n" +
                "=CF=F0=E8=E2=E5=F2"
        ).utf8)

        let message = try MIME.parse(raw)
        #expect(message.subject == "Привет")
        #expect(message.plainBody == "Привет")
    }

    @Test func parseMultipartAttachmentRFC2231AndBase64() throws {
        let raw = Data("""
        Content-Type: multipart/mixed; boundary="b"

        --b
        Content-Type: text/plain; charset=utf-8

        hello
        --b
        Content-Type: application/octet-stream; name*=utf-8''report%20%D1%84%D0%B0%D0%B9%D0%BB.bin
        Content-Disposition: attachment; filename*=utf-8''report%20%D1%84%D0%B0%D0%B9%D0%BB.bin
        Content-Transfer-Encoding: base64

        AQID
        --b--
        """.replacingOccurrences(of: "\n", with: "\r\n").utf8)

        let message = try MIME.parse(raw)
        #expect(message.plainBody == "hello")
        #expect(message.attachments.count == 1)
        #expect(message.attachments[0].filename == "report файл.bin")
        #expect(message.attachments[0].data == Data([1, 2, 3]))
    }

    @Test func parseRFC2231ContinuationFilename() throws {
        let raw = Data("""
        Content-Type: multipart/mixed; boundary=x

        --x
        Content-Type: application/pdf
        Content-Disposition: attachment; filename*0*=utf-8''report%20; filename*1*=%D1%84%D0%B0%D0%B9%D0%BB.pdf
        Content-Transfer-Encoding: base64

        AA==
        --x--
        """.replacingOccurrences(of: "\n", with: "\r\n").utf8)

        let message = try MIME.parse(raw)
        #expect(message.attachments.first?.filename == "report файл.pdf")
    }

    @Test func buildAndParseRoundtripWithAttachment() throws {
        let outgoing = MIMEOutgoingMessage(
            from: "alice@example.com",
            to: ["bob@example.com"],
            subject: "Тестовое письмо",
            plainBody: "Привет, мир",
            htmlBody: "<b>Привет, мир</b>",
            attachments: [
                .init(filename: "файл.txt", mimeType: "text/plain", data: Data("payload".utf8)),
            ]
        )

        let built = MIME.build(outgoing)
        let raw = String(decoding: built, as: UTF8.self)
        #expect(raw.contains("Subject: =?UTF-8?B?"))
        #expect(raw.contains("filename*=utf-8''"))

        let parsed = try MIME.parse(built)
        #expect(parsed.subject == "Тестовое письмо")
        #expect(parsed.plainBody?.contains("Привет") == true)
        #expect(parsed.attachments.count == 1)
        #expect(parsed.attachments[0].filename == "файл.txt")
        #expect(parsed.attachments[0].data == Data("payload".utf8))
    }

    @Test func bccHeaderIsOmittedUnlessRequested() {
        let hidden = MIMEOutgoingMessage(
            from: "alice@example.com",
            to: ["bob@example.com"],
            blindCarbonCopy: ["secret@example.com"],
            subject: "Hello",
            plainBody: "Body"
        )
        let visible = MIMEOutgoingMessage(
            from: "alice@example.com",
            to: ["bob@example.com"],
            blindCarbonCopy: ["secret@example.com"],
            includesBlindCarbonCopyHeader: true,
            subject: "Hello",
            plainBody: "Body"
        )

        let hiddenRaw = String(decoding: MIME.build(hidden), as: UTF8.self)
        let visibleRaw = String(decoding: MIME.build(visible), as: UTF8.self)
        #expect(!hiddenRaw.contains("Bcc:"))
        #expect(visibleRaw.contains("Bcc: secret@example.com"))
    }

    @Test func foldedRFC2047WordsDecodeAcrossTheLineBreak() throws {
        let lines = [
            "Subject: =?UTF-8?B?0J/RgNC4",
            " 0LLQtdGC?=",
            "From: =?UTF-8?Q?=D0=92=D0=BB=D0=B0=D0=B4?=",
            " =?UTF-8?Q?=D0=B8=D0=BC=D0=B8=D1=80?= <v@example.com>",
            "",
            "Body",
        ]
        let raw = Data(lines.joined(separator: "\r\n").utf8)

        let message = try MIME.parse(raw)
        #expect(message.subject == "Привет")
        let from = message.headers.first { $0.name == "From" }?.value
        #expect(from == "Владимир <v@example.com>")
        #expect(MIME.decodedHeader("=?utf-8?B?0J/RgNC4 0LLQtdGC?=") == "Привет")
        #expect(MIME.decodedHeader("Hello") == "Hello")
    }

    @Test func decodesBrokenEncodedWordSeparator() {
        let broken = "=?UTF-8?B?0J/RgNC40LLQtdGC?==?UTF-8?B?INC80LjRgA==?="
        #expect(MIME.decodedHeader(broken) == "Привет мир")
    }

    @Test func joinsEncodedWordsSplitInsideACharacter() throws {
        let from = [
            "=?utf-8?Q?=D0=90=D0=9B=D0=AC=D0=A4=D0=90=2D=D0=91=D0=90=D0=9D=D0?=",
            "=?utf-8?Q?=9A_=D0=94=D0=B5=D0=BF=D0=BE=D0=B7=D0=B8=D1=82=D0=B0=D1=80?=",
            "=?utf-8?Q?=D0=B8=D0=B9?= <no-reply-corporate-actions@alfabank.ru>",
        ].joined()
        let expectedFrom = "АЛЬФА-БАНК Депозитарий <no-reply-corporate-actions@alfabank.ru>"
        #expect(MIME.decodedHeader(from) == expectedFrom)

        let stored = [
            "=?utf-8?Q?=D0=90=D0=9B=D0=AC=D0=A4=D0=90=2D=D0=91=D0=90=D0=9D=D0?=",
            "=?utf-8?Q?=9A_=D0=94=D0=B5=D0=BF=D0=BE=D0=B7=D0=B8=D1=82=D0=B0=D1=80?=ий",
            " <no-reply-corporate-actions@alfabank.ru>",
        ].joined()
        #expect(MIME.decodedHeader(stored) == expectedFrom)

        let subject = [
            "=?utf-8?B?0JLRi9C/0LvQsNGC0LAg0LrRg9C/0L7QvdCwINC/0L4g0L7Q?=",
            " =?utf-8?B?sdC70LjQs9Cw0YbQuNGP0Lwg0J7QntCeICLQntGA0LPQsNC90LjQuiDQ?=",
            " =?utf-8?B?v9Cw0YDQuiIg0L3QsCDQstCw0Ygg0YHRh9GR0YIg?=",
        ].joined()
        let expectedSubject = "Выплата купона по облигациям ООО \"Органик парк\" на ваш счёт "
        #expect(MIME.decodedHeader(subject) == expectedSubject)

        let displayName = [
            "=?utf-8?Q?=D0=A1=D0=9A_=D0=AD=D0=B2=D0=B5=D1=80=D0=B8=D1=8F_=D0=9B?=",
            " =?utf-8?Q?=D0=B0=D0=B9=D1=84?=",
        ].joined()
        #expect(MIME.decodedHeader(displayName) == "СК Эверия Лайф")

        let raw = Data(([
            "From: \(from)",
            "Subject: =?utf-8?B?0JLRi9C/0LvQsNGC0LAg0LrRg9C/0L7QvdCwINCR0LjRgNC2?=",
            " =?utf-8?B?0LXQstGL0LUg0L7QsdC70LjQs9Cw0YbQuNC4INCe0J7QniAi0J7RgNCz?=",
            " =?utf-8?B?0LDQvdC40Log0L/QsNGA0LoiINGB0LXRgNC40Lgg0JHQni3QnzAyIChS?=",
            " =?utf-8?B?VTAwMEExMENTODMpLg==?=",
            "",
            "Body",
        ].joined(separator: "\r\n")).utf8)
        let message = try MIME.parse(raw)
        let expectedCoupon = "Выплата купона Биржевые облигации ООО \"Органик парк\" серии БО-П02 (RU000A10CS83)."
        #expect(message.subject == expectedCoupon)
        #expect(message.headers.first { $0.name == "From" }?.value == expectedFrom)
    }

    @Test func foldsQuotedPrintableLinesAndEncodedWords() {
        let line = String(repeating: "A", count: 200)
        let encoded = MIMECodec.encodeQuotedPrintable(Data(line.utf8))
        for row in encoded.components(separatedBy: "\n") {
            let content = row.hasSuffix("\r") ? String(row.dropLast()) : row
            #expect(content.count <= 76)
        }
        let decoded = MIMECodec.decodeQuotedPrintable(Data(encoded.utf8))
        #expect(decoded == Data(line.utf8))

        let subject = String(repeating: "Я", count: 40)
        let header = MIMECodec.encodeRFC2047IfNeeded(subject)
        let words = header.components(separatedBy: "\r\n ")
        #expect(words.count > 1)
        for word in words {
            #expect(word.count <= 75)
            #expect(word.hasPrefix("=?UTF-8?B?"))
        }
        #expect(MIME.decodedHeader(header) == subject)
    }

    @Test func rejectsMessagesNestedPastTheLimit() throws {
        let shallow = try MIME.parse(Data(nestedMIME(depth: 3).utf8))
        #expect(shallow.plainBody == "Hi")
        #expect(throws: MIMEError.nestingTooDeep) {
            try MIME.parse(Data(nestedMIME(depth: MIMELimits.maxDepth + 1).utf8))
        }
    }

    @Test func rejectsMessagesPastTheSizeLimit() {
        let raw = Data(count: MIMELimits.maxBytes + 1)
        #expect(throws: MIMEError.messageTooLarge) {
            try MIME.parse(raw)
        }
    }
}

private func nestedMIME(depth: Int) -> String {
    if depth == 0 {
        return "Content-Type: text/plain; charset=utf-8\r\n\r\nHi"
    }
    let boundary = "nest\(depth)"
    let inner = nestedMIME(depth: depth - 1)
    return "Content-Type: multipart/mixed; boundary=\(boundary)\r\n\r\n--\(boundary)\r\n\(inner)\r\n--\(boundary)--"
}
