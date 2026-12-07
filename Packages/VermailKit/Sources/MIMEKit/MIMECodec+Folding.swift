import Foundation

extension MIMECodec {
    /// RFC 2045: a quoted-printable line is at most 76 characters, including a soft break.
    static func encodeQuotedPrintable(_ data: Data) -> String {
        var output = ""
        var column = 0
        for byte in data {
            if byte == 0x0D {
                continue
            }
            if byte == 0x0A {
                output += MIME.lineBreak
                column = 0
                continue
            }
            let token = quotedPrintableToken(byte, column: column)
            if column > 0, column + token.count > 75 {
                output += "="
                output += MIME.lineBreak
                column = 0
            }
            output += token
            column += token.count
        }
        return output
    }

    /// RFC 2047: each encoded-word is at most 75 characters.
    static func encodeRFC2047IfNeeded(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { !$0.isASCII }) else {
            return text
        }
        var words: [String] = []
        var chunk = Data()
        for scalar in text.unicodeScalars {
            let encoded = Data(String(scalar).utf8)
            if !chunk.isEmpty, chunk.count + encoded.count > 45 {
                words.append(encodedWord(chunk))
                chunk.removeAll(keepingCapacity: true)
            }
            chunk.append(encoded)
        }
        if !chunk.isEmpty {
            words.append(encodedWord(chunk))
        }
        return words.joined(separator: "\r\n ")
    }

    private static func quotedPrintableToken(_ byte: UInt8, column: Int) -> String {
        let literal = byte == 0x09 || byte == 0x20 || (byte >= 0x21 && byte <= 0x7E && byte != 0x3D)
        if literal, byte != 0x20, byte != 0x09 {
            return String(UnicodeScalar(byte))
        }
        if literal, column < 73 {
            return String(UnicodeScalar(byte))
        }
        return String(format: "=%02X", byte)
    }

    private static func encodedWord(_ data: Data) -> String {
        "=?UTF-8?B?\(data.base64EncodedString())?="
    }
}
