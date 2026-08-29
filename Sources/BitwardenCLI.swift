import Foundation

// MARK: - Vault items as the CLI reports them

struct BWItem: Identifiable, Hashable {
    let id: String
    let name: String
    let username: String
    let uris: [String]
    let hasTOTP: Bool
    let organizationId: String?

    var subtitle: String {
        var parts = [String]()
        if !username.isEmpty { parts.append(username) }
        if let host = uris.first { parts.append(host) }
        if hasTOTP { parts.append("already has a code") }
        return parts.joined(separator: " · ")
    }
}

/// One decoded account paired with the vault item it should be written into.
struct BWMatch: Identifiable {
    let id: UUID
    var account: OTPAccount
    var candidates: [BWItem]
    var chosen: BWItem?      // nil means "create a new item"
    var enabled: Bool
    var result: String?      // filled in after Apply
    var failed: Bool = false
}

enum BWStatus: String {
    case unauthenticated, locked, unlocked, unknown
}

// MARK: - CLI driver

enum BitwardenCLI {

    static let searchPaths = [
        "/opt/homebrew/bin/bw",
        "/usr/local/bin/bw",
        "/opt/homebrew/opt/bitwarden-cli/bin/bw",
    ]

    static func locate() -> String? {
        for p in searchPaths where FileManager.default.isExecutableFile(atPath: p) { return p }
        // fall back to a login-shell lookup, for nvm/asdf style installs
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v bw"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
        var ok: Bool { status == 0 }
        var message: String {
            let e = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return e.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : e
        }
    }

    static func run(_ args: [String], session: String?, binary: String) -> Output {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = args + ["--nointeraction", "--raw"]

        var env = ProcessInfo.processInfo.environment
        let extra = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = (env["PATH"].map { "\($0):\(extra)" }) ?? extra
        if let s = session, !s.isEmpty { env["BW_SESSION"] = s }
        p.environment = env

        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        do { try p.run() } catch {
            return Output(status: -1, stdout: "", stderr: "Could not run bw: \(error.localizedDescription)")
        }

        // Read before waiting so a large vault cannot fill the pipe buffer and deadlock.
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        return Output(status: p.terminationStatus,
                      stdout: String(decoding: outData, as: UTF8.self),
                      stderr: String(decoding: errData, as: UTF8.self))
    }

    static func status(session: String?, binary: String) -> (BWStatus, String) {
        let out = run(["status"], session: session, binary: binary)
        guard out.ok,
              let data = out.stdout.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["status"] as? String else {
            return (.unknown, out.message)
        }
        let email = (obj["userEmail"] as? String) ?? ""
        return (BWStatus(rawValue: raw) ?? .unknown, email)
    }

    static func listItems(session: String, binary: String) -> Result<[BWItem], String> {
        let out = run(["list", "items"], session: session, binary: binary)
        guard out.ok else { return .failure(out.message) }
        guard let data = out.stdout.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return .failure("Could not parse the vault listing returned by bw.")
        }

        let items: [BWItem] = array.compactMap { obj in
            guard (obj["type"] as? Int) == 1 else { return nil }   // logins only
            guard let id = obj["id"] as? String else { return nil }
            let login = obj["login"] as? [String: Any]
            let totp = login?["totp"] as? String
            let uris = (login?["uris"] as? [[String: Any]])?.compactMap { $0["uri"] as? String } ?? []
            return BWItem(id: id,
                          name: (obj["name"] as? String) ?? "",
                          username: (login?["username"] as? String) ?? "",
                          uris: uris,
                          hasTOTP: !(totp ?? "").isEmpty,
                          organizationId: obj["organizationId"] as? String)
        }
        return .success(items)
    }

    /// Fetch, mutate `login.totp`, re-encode. Never rewrites any other field.
    static func setTOTP(itemID: String, totp: String, session: String, binary: String) -> Result<Void, String> {
        let got = run(["get", "item", itemID], session: session, binary: binary)
        guard got.ok else { return .failure(got.message) }
        guard let data = got.stdout.data(using: .utf8),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure("Could not parse item \(itemID).")
        }

        var login = (obj["login"] as? [String: Any]) ?? [:]
        login["totp"] = totp
        obj["login"] = login

        guard let encoded = try? JSONSerialization.data(withJSONObject: obj) else {
            return .failure("Could not re-encode item \(itemID).")
        }
        let b64 = encoded.base64EncodedString()

        let edited = run(["edit", "item", itemID, b64], session: session, binary: binary)
        guard edited.ok else { return .failure(friendly(edited.message)) }
        return .success(())
    }

    static func createItem(_ a: OTPAccount, session: String, binary: String) -> Result<Void, String> {
        var login: [String: Any] = [
            "username": a.account,
            "password": NSNull(),
            "totp": a.otpauthURI,
        ]
        if !a.website.isEmpty {
            login["uris"] = [["match": NSNull(), "uri": a.website]]
        }
        let item: [String: Any] = [
            "type": 1,
            "name": a.displayTitle,
            "notes": a.quirks.isEmpty ? NSNull()
                        : "Non-default OTP parameters: " + a.quirks.joined(separator: ", ") as Any,
            "favorite": false,
            "login": login,
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: item) else {
            return .failure("Could not encode a new item for \(a.displayTitle).")
        }
        let created = run(["create", "item", encoded.base64EncodedString()], session: session, binary: binary)
        guard created.ok else { return .failure(friendly(created.message)) }
        return .success(())
    }

    static func sync(session: String, binary: String) -> String? {
        let out = run(["sync"], session: session, binary: binary)
        return out.ok ? nil : out.message
    }

    private static func friendly(_ message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("premium") {
            return "Bitwarden refused the write because storing TOTP in the vault is a Premium feature. "
                 + "Upgrade the account, or keep these codes in the free Bitwarden Authenticator app instead. "
                 + "(bw said: \(message))"
        }
        return message
    }

    // MARK: Matching

    private static func normalize(_ s: String) -> String {
        s.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
    }

    private static func host(of s: String) -> String {
        var t = s.lowercased()
        for prefix in ["https://", "http://", "androidapp://"] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        if let slash = t.firstIndex(of: "/") { t = String(t[t.startIndex ..< slash]) }
        if t.hasPrefix("www.") { t = String(t.dropFirst(4)) }
        return t
    }

    /// Higher is better. 0 means no meaningful relationship.
    static func score(_ a: OTPAccount, _ item: BWItem) -> Int {
        let issuer = normalize(a.issuer)
        let acct = normalize(a.account)
        let itemName = normalize(item.name)
        let itemUser = normalize(item.username)

        var s = 0

        if !issuer.isEmpty && !itemName.isEmpty {
            if issuer == itemName { s += 60 }
            else if itemName.contains(issuer) || issuer.contains(itemName) { s += 35 }
        }
        if !acct.isEmpty && !itemUser.isEmpty {
            if acct == itemUser { s += 45 }
            else if itemUser.contains(acct) || acct.contains(itemUser) { s += 20 }
        }
        if !a.website.isEmpty {
            let wanted = host(of: a.website)
            if !wanted.isEmpty && item.uris.contains(where: { host(of: $0) == wanted }) { s += 25 }
        }
        if !issuer.isEmpty, item.uris.contains(where: { host(of: $0).contains(issuer) }) { s += 20 }

        if s > 0 && item.hasTOTP { s -= 15 }   // deprioritise items that already carry a code
        return s
    }

    static func buildMatches(accounts: [OTPAccount], items: [BWItem]) -> [BWMatch] {
        accounts.map { a in
            let ranked = items
                .map { (item: $0, s: score(a, $0)) }
                .filter { $0.s >= 30 }
                .sorted { $0.s > $1.s }
                .prefix(6)
                .map(\.item)
            return BWMatch(id: a.id, account: a, candidates: Array(ranked),
                           chosen: ranked.first, enabled: true)
        }
    }
}
