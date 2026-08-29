import Foundation
import CryptoKit

// MARK: - Errors

/// Lets helper APIs return `Result<T, String>` for plain human-readable failures.
extension String: @retroactive Error {}


enum OTPError: LocalizedError {
    case truncated
    case malformed(String)
    case notAnOTPURI
    case missingDataParam
    case badBase64
    case badBase32
    case noAccounts

    var errorDescription: String? {
        switch self {
        case .truncated:        return "The payload ended unexpectedly — the QR data looks truncated."
        case .malformed(let d): return "Malformed migration payload: \(d)"
        case .notAnOTPURI:      return "Not an otpauth-migration:// or otpauth:// URI."
        case .missingDataParam: return "The otpauth-migration URI has no ?data= parameter."
        case .badBase64:        return "The ?data= parameter is not valid base64."
        case .badBase32:        return "That secret is not valid Base32."
        case .noAccounts:       return "No accounts were found in that payload."
        }
    }
}

// MARK: - Base32 (RFC 4648)

enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func encode(_ bytes: [UInt8], padded: Bool = false) -> String {
        var out = ""
        var buffer = 0
        var bits = 0
        for b in bytes {
            buffer = (buffer << 8) | Int(b)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        if padded { while out.count % 8 != 0 { out.append("=") } }
        return out
    }

    static func decode(_ string: String) -> [UInt8]? {
        var lookup = [Character: Int]()
        for (i, c) in alphabet.enumerated() { lookup[c] = i }
        var out = [UInt8]()
        var buffer = 0
        var bits = 0
        for raw in string.uppercased() {
            if raw == "=" || raw == " " || raw == "-" { continue }
            guard let v = lookup[raw] else { return nil }
            buffer = (buffer << 5) | v
            bits += 5
            if bits >= 8 {
                out.append(UInt8((buffer >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        return out.isEmpty ? nil : out
    }
}

// MARK: - Minimal protobuf wire-format reader

struct ProtoReader {
    private let b: [UInt8]
    private var i: Int = 0

    init(_ bytes: [UInt8]) { self.b = bytes }

    var isAtEnd: Bool { i >= b.count }

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard i < b.count else { throw OTPError.truncated }
            let byte = b[i]
            i += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { throw OTPError.malformed("varint too long") }
        }
    }

    mutating func readTag() throws -> (field: Int, wire: Int) {
        let t = try readVarint()
        return (Int(t >> 3), Int(t & 7))
    }

    mutating func readLengthDelimited() throws -> [UInt8] {
        let n = Int(try readVarint())
        guard n >= 0, i + n <= b.count else { throw OTPError.truncated }
        defer { i += n }
        return Array(b[i ..< (i + n)])
    }

    mutating func skip(wire: Int) throws {
        switch wire {
        case 0: _ = try readVarint()
        case 1: guard i + 8 <= b.count else { throw OTPError.truncated }; i += 8
        case 2: _ = try readLengthDelimited()
        case 5: guard i + 4 <= b.count else { throw OTPError.truncated }; i += 4
        default: throw OTPError.malformed("unsupported wire type \(wire)")
        }
    }
}

// MARK: - Model

enum OTPAlgorithm: String, CaseIterable, Codable, Hashable {
    case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512", md5 = "MD5"

    /// Google Authenticator migration proto: 0 unspecified, 1 SHA1, 2 SHA256, 3 SHA512, 4 MD5
    static func fromProto(_ v: UInt64) -> OTPAlgorithm {
        switch v {
        case 2: return .sha256
        case 3: return .sha512
        case 4: return .md5
        default: return .sha1
        }
    }
}

enum OTPKind: String, Codable, Hashable {
    case totp, hotp
    /// proto: 0 unspecified, 1 HOTP, 2 TOTP
    static func fromProto(_ v: UInt64) -> OTPKind { v == 1 ? .hotp : .totp }
}

struct OTPAccount: Identifiable, Hashable {
    let id = UUID()
    var account: String          // the user-identifying part, e.g. vit@example.com
    var issuer: String           // the service, e.g. GitHub
    var secret: [UInt8]
    var algorithm: OTPAlgorithm = .sha1
    var digits: Int = 6
    var kind: OTPKind = .totp
    var counter: UInt64 = 0
    var period: Int = 30
    var website: String = ""     // user-editable; Apple Passwords matches on this

    // transient migration progress, tracked per session only
    var doneApple = false
    var doneBitwarden = false

    var secretBase32: String { Base32.encode(secret) }

    var displayTitle: String {
        if !issuer.isEmpty { return issuer }
        if !account.isEmpty { return account }
        return "Unnamed"
    }

    var label: String {
        if !issuer.isEmpty && !account.isEmpty { return "\(issuer):\(account)" }
        return issuer.isEmpty ? account : issuer
    }

    /// Non-default parameters that a target app must honour or the codes will not match.
    var quirks: [String] {
        var q = [String]()
        if algorithm != .sha1 { q.append(algorithm.rawValue) }
        if digits != 6 { q.append("\(digits) digits") }
        if period != 30 { q.append("\(period)s period") }
        if kind == .hotp { q.append("HOTP counter \(counter)") }
        return q
    }

    var otpauthURI: String {
        func encPath(_ s: String) -> String {
            var cs = CharacterSet.urlPathAllowed
            cs.remove(charactersIn: "/:?#[]@")
            return s.addingPercentEncoding(withAllowedCharacters: cs) ?? s
        }
        func encQuery(_ s: String) -> String {
            var cs = CharacterSet.urlQueryAllowed
            cs.remove(charactersIn: "&=+?#")
            return s.addingPercentEncoding(withAllowedCharacters: cs) ?? s
        }

        var labelPart = ""
        if !issuer.isEmpty && !account.isEmpty {
            labelPart = "\(encPath(issuer)):\(encPath(account))"
        } else {
            labelPart = encPath(issuer.isEmpty ? account : issuer)
        }

        var items = ["secret=\(secretBase32)"]
        if !issuer.isEmpty { items.append("issuer=\(encQuery(issuer))") }
        items.append("algorithm=\(algorithm.rawValue)")
        items.append("digits=\(digits)")
        if kind == .totp {
            items.append("period=\(period)")
        } else {
            items.append("counter=\(counter)")
        }
        return "otpauth://\(kind.rawValue)/\(labelPart)?" + items.joined(separator: "&")
    }
}

// MARK: - Code generation (RFC 4226 / 6238)

enum OTPGenerator {
    private static let powers: [UInt32] = [1, 10, 100, 1_000, 10_000, 100_000,
                                           1_000_000, 10_000_000, 100_000_000, 1_000_000_000]

    static func hotp(secret: [UInt8], counter: UInt64, digits: Int, algorithm: OTPAlgorithm) -> String {
        guard !secret.isEmpty else { return String(repeating: "-", count: max(digits, 1)) }
        let key = SymmetricKey(data: Data(secret))
        var be = counter.bigEndian
        let message = withUnsafeBytes(of: &be) { Data($0) }

        let mac: Data
        switch algorithm {
        case .sha1:   mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: mac = Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: mac = Data(HMAC<SHA512>.authenticationCode(for: message, using: key))
        case .md5:    mac = Data(HMAC<Insecure.MD5>.authenticationCode(for: message, using: key))
        }

        guard mac.count >= 20 || mac.count >= 4 else { return String(repeating: "-", count: digits) }
        let bytes = [UInt8](mac)
        let offset = Int(bytes[bytes.count - 1] & 0x0F)
        guard offset + 4 <= bytes.count else { return String(repeating: "-", count: digits) }
        let binary = (UInt32(bytes[offset] & 0x7F) << 24)
                   | (UInt32(bytes[offset + 1]) << 16)
                   | (UInt32(bytes[offset + 2]) << 8)
                   |  UInt32(bytes[offset + 3])

        let d = min(max(digits, 1), 9)
        let value = binary % powers[d]
        return String(format: "%0\(d)u", value)
    }

    static func code(for a: OTPAccount, at date: Date = Date()) -> String {
        switch a.kind {
        case .hotp:
            return hotp(secret: a.secret, counter: a.counter, digits: a.digits, algorithm: a.algorithm)
        case .totp:
            let step = max(a.period, 1)
            let counter = UInt64(floor(date.timeIntervalSince1970 / Double(step)))
            return hotp(secret: a.secret, counter: counter, digits: a.digits, algorithm: a.algorithm)
        }
    }

    /// Seconds remaining in the current TOTP window.
    static func secondsRemaining(for a: OTPAccount, at date: Date = Date()) -> Int {
        guard a.kind == .totp else { return 0 }
        let step = Double(max(a.period, 1))
        return Int(step - date.timeIntervalSince1970.truncatingRemainder(dividingBy: step))
    }
}

// MARK: - Decoding otpauth-migration:// and otpauth://

enum OTPDecoder {

    /// Accepts an otpauth-migration URI, a bare base64 payload, or a plain otpauth:// URI.
    static func decode(text raw: String) throws -> [OTPAccount] {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw OTPError.notAnOTPURI }

        if s.lowercased().hasPrefix("otpauth-migration://") {
            return try decodeMigration(uri: s)
        }
        if s.lowercased().hasPrefix("otpauth://") {
            return [try decodeSingle(uri: s)]
        }
        // Tolerate a bare base64 payload pasted without the URI wrapper.
        if let data = base64Decode(s) {
            let accounts = try parsePayload([UInt8](data))
            if !accounts.isEmpty { return accounts }
        }
        throw OTPError.notAnOTPURI
    }

    /// Decode many lines at once, collecting per-line failures rather than aborting.
    static func decodeMany(text: String) -> (accounts: [OTPAccount], errors: [String]) {
        var accounts = [OTPAccount]()
        var errors = [String]()
        let lines = text
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        for line in lines {
            do {
                accounts.append(contentsOf: try decode(text: line))
            } catch {
                let preview = line.count > 48 ? String(line.prefix(48)) + "…" : line
                errors.append("\(preview) — \(error.localizedDescription)")
            }
        }
        return (accounts, errors)
    }

    private static func base64Decode(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: " ", with: "+")   // undo naive form-decoding
                 .replacingOccurrences(of: "\n", with: "")
                 .replacingOccurrences(of: "\r", with: "")
        // tolerate URL-safe base64 too
        if t.contains("-") || t.contains("_") {
            t = t.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        }
        while t.count % 4 != 0 { t.append("=") }
        return Data(base64Encoded: t, options: [.ignoreUnknownCharacters])
    }

    static func decodeMigration(uri: String) throws -> [OTPAccount] {
        guard let range = uri.range(of: "data=") else { throw OTPError.missingDataParam }
        var value = String(uri[range.upperBound...])
        if let amp = value.firstIndex(of: "&") { value = String(value[value.startIndex ..< amp]) }
        let decoded = value.removingPercentEncoding ?? value
        guard let data = base64Decode(decoded) else { throw OTPError.badBase64 }
        let accounts = try parsePayload([UInt8](data))
        guard !accounts.isEmpty else { throw OTPError.noAccounts }
        return accounts
    }

    /// MigrationPayload { repeated OtpParameters otp_parameters = 1; ... }
    private static func parsePayload(_ bytes: [UInt8]) throws -> [OTPAccount] {
        var reader = ProtoReader(bytes)
        var accounts = [OTPAccount]()
        while !reader.isAtEnd {
            let (field, wire) = try reader.readTag()
            if field == 1 && wire == 2 {
                let sub = try reader.readLengthDelimited()
                if let a = try parseParameters(sub) { accounts.append(a) }
            } else {
                try reader.skip(wire: wire)
            }
        }
        return accounts
    }

    /// OtpParameters { bytes secret=1; string name=2; string issuer=3;
    ///                 Algorithm algorithm=4; DigitCount digits=5; OtpType type=6; int64 counter=7 }
    private static func parseParameters(_ bytes: [UInt8]) throws -> OTPAccount? {
        var reader = ProtoReader(bytes)
        var secret = [UInt8]()
        var name = ""
        var issuer = ""
        var algorithm = OTPAlgorithm.sha1
        var digits = 6
        var kind = OTPKind.totp
        var counter: UInt64 = 0

        while !reader.isAtEnd {
            let (field, wire) = try reader.readTag()
            switch (field, wire) {
            case (1, 2): secret = try reader.readLengthDelimited()
            case (2, 2): name = String(decoding: try reader.readLengthDelimited(), as: UTF8.self)
            case (3, 2): issuer = String(decoding: try reader.readLengthDelimited(), as: UTF8.self)
            case (4, 0): algorithm = OTPAlgorithm.fromProto(try reader.readVarint())
            case (5, 0): digits = (try reader.readVarint()) == 2 ? 8 : 6
            case (6, 0): kind = OTPKind.fromProto(try reader.readVarint())
            case (7, 0): counter = try reader.readVarint()
            default:     try reader.skip(wire: wire)
            }
        }

        guard !secret.isEmpty else { return nil }

        let (iss, acct) = splitLabel(name: name, issuer: issuer)

        return OTPAccount(account: acct, issuer: iss, secret: secret,
                          algorithm: algorithm, digits: digits, kind: kind,
                          counter: counter, period: 30)
    }

    /// Separate "Issuer:account" into its parts.
    ///
    /// The Key URI format allows an optional space after the colon, which makes the split
    /// ambiguous: "encoding: ¿äÄéÉ? (demo)" is a *name* that happens to contain a colon,
    /// not an issuer prefix. Google Authenticator writes real prefixes without a space,
    /// so a space after the colon means leave the name alone. Under-splitting only costs
    /// a longer display label; over-splitting invents an issuer that was never there.
    static func splitLabel(name: String, issuer: String) -> (issuer: String, account: String) {
        let iss = issuer.trimmingCharacters(in: .whitespaces)

        if !iss.isEmpty {
            // Google Authenticator repeats the issuer inside `name`; drop the duplicate.
            if name.hasPrefix(iss + ":") {
                return (iss, String(name.dropFirst(iss.count + 1)).trimmingCharacters(in: .whitespaces))
            }
            return (iss, name)
        }

        guard let colon = name.firstIndex(of: ":") else { return ("", name) }
        let prefix = String(name[name.startIndex ..< colon])
        let suffix = String(name[name.index(after: colon)...])
        guard !prefix.isEmpty, !suffix.isEmpty, !(suffix.first?.isWhitespace ?? true) else {
            return ("", name)
        }
        return (prefix.trimmingCharacters(in: .whitespaces),
                suffix.trimmingCharacters(in: .whitespaces))
    }

    /// A plain otpauth://totp/Label?secret=…&issuer=… URI.
    static func decodeSingle(uri: String) throws -> OTPAccount {
        guard let comps = URLComponents(string: uri), let host = comps.host?.lowercased() else {
            throw OTPError.notAnOTPURI
        }
        let kind: OTPKind = (host == "hotp") ? .hotp : .totp

        var label = comps.path
        if label.hasPrefix("/") { label.removeFirst() }
        label = label.removingPercentEncoding ?? label

        var query = [String: String]()
        for item in comps.queryItems ?? [] {
            query[item.name.lowercased()] = item.value ?? ""
        }

        let (issuer, account) = splitLabel(name: label, issuer: query["issuer"] ?? "")

        guard let secretString = query["secret"],
              let secret = Base32.decode(secretString), !secret.isEmpty else {
            throw OTPError.badBase32
        }

        let algorithm = OTPAlgorithm(rawValue: (query["algorithm"] ?? "SHA1").uppercased()) ?? .sha1
        let digits = Int(query["digits"] ?? "6") ?? 6
        let period = Int(query["period"] ?? "30") ?? 30
        let counter = UInt64(query["counter"] ?? "0") ?? 0

        return OTPAccount(account: account, issuer: issuer, secret: secret,
                          algorithm: algorithm, digits: max(6, min(digits, 8)), kind: kind,
                          counter: counter, period: max(1, period))
    }
}

// MARK: - Website guessing

enum WebsiteGuess {
    private static let known: [String: String] = [
        "google": "google.com", "github": "github.com", "gitlab": "gitlab.com",
        "amazon": "amazon.com", "aws": "aws.amazon.com", "microsoft": "microsoft.com",
        "dropbox": "dropbox.com", "facebook": "facebook.com", "instagram": "instagram.com",
        "x": "x.com", "twitter": "x.com", "reddit": "reddit.com", "linkedin": "linkedin.com",
        "slack": "slack.com", "atlassian": "atlassian.com", "bitbucket": "bitbucket.org",
        "cloudflare": "cloudflare.com", "digitalocean": "digitalocean.com",
        "npm": "npmjs.com", "pypi": "pypi.org", "docker": "hub.docker.com",
        "binance": "binance.com", "kraken": "kraken.com", "coinbase": "coinbase.com",
        "paypal": "paypal.com", "protonmail": "proton.me", "proton": "proton.me",
        "bitwarden": "bitwarden.com", "apple": "apple.com", "namecheap": "namecheap.com",
        "heroku": "heroku.com", "stripe": "stripe.com", "zoom": "zoom.us",
    ]

    /// A plausible website for a well-known issuer, so Apple Passwords can match the entry.
    /// Returns "" rather than guessing wildly — a wrong URL is worse than none.
    static func forIssuer(_ issuer: String) -> String {
        let key = issuer.lowercased().trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return "" }

        if let hit = known[key] { return hit }

        // Substring matching only for keys long enough to be meaningful. Short keys produce
        // absurd hits: "x" matches "Example Corp", "aws" matches "Lawson".
        for (name, site) in known where name.count >= 4 && key.contains(name) { return site }

        if key.contains("."), !key.contains(" ") { return key }
        return ""
    }
}
