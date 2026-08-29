import Foundation

enum ExportFormat: String, CaseIterable, Identifiable {
    case applePasswords = "Apple Passwords CSV"
    case bitwarden      = "Bitwarden CSV"
    case otpauthList    = "otpauth:// URI list"
    case json           = "JSON"

    var id: String { rawValue }

    var filename: String {
        switch self {
        case .applePasswords: return "apple-passwords-import.csv"
        case .bitwarden:      return "bitwarden-import.csv"
        case .otpauthList:    return "otpauth-uris.txt"
        case .json:           return "otp-accounts.json"
        }
    }

    var blurb: String {
        switch self {
        case .applePasswords:
            return "Six columns, UTF-8 without BOM, as the Passwords app requires. "
                 + "Import with Passwords ▸ File ▸ Import Passwords…"
        case .bitwarden:
            return "The 11-column individual-vault format, secret in login_totp. "
                 + "Import at Web vault ▸ Tools ▸ Import data ▸ Bitwarden (csv)."
        case .otpauthList:
            return "One otpauth:// URI per line — the raw material for any other tool."
        case .json:
            return "Everything decoded, including algorithm and digits. A backup, not an import file."
        }
    }

    /// Both CSV importers create new items; neither merges into an existing entry.
    var createsDuplicates: Bool {
        self == .applePasswords || self == .bitwarden
    }
}

enum Exporter {

    // MARK: CSV helpers

    static func csvField(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    static func csvRow(_ fields: [String]) -> String {
        fields.map(csvField).joined(separator: ",")
    }

    // MARK: Builders

    static func build(_ format: ExportFormat, from accounts: [OTPAccount]) -> String {
        switch format {
        case .applePasswords: return appleCSV(accounts)
        case .bitwarden:      return bitwardenCSV(accounts)
        case .otpauthList:    return accounts.map(\.otpauthURI).joined(separator: "\n") + "\n"
        case .json:           return json(accounts)
        }
    }

    /// Apple Passwords expects exactly these six case-sensitive headers.
    static func appleCSV(_ accounts: [OTPAccount]) -> String {
        var lines = ["Title,URL,Username,Password,Notes,OTPAuth"]
        for a in accounts {
            lines.append(csvRow([
                a.displayTitle,
                a.website,
                a.account,
                "",                                   // no password to offer; see the warning in the UI
                a.quirks.isEmpty ? "" : "Non-default OTP parameters: " + a.quirks.joined(separator: ", "),
                a.otpauthURI,
            ]))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Bitwarden individual-vault CSV. Headers and field names are case-sensitive.
    static func bitwardenCSV(_ accounts: [OTPAccount]) -> String {
        var lines = ["folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp"]
        for a in accounts {
            lines.append(csvRow([
                "",                                   // folder
                "0",                                  // favorite
                "login",                              // type
                a.displayTitle,                       // name
                a.quirks.isEmpty ? "" : "Non-default OTP parameters: " + a.quirks.joined(separator: ", "),
                "",                                   // fields
                "0",                                  // reprompt
                a.website,                            // login_uri
                a.account,                            // login_username
                "",                                   // login_password
                a.otpauthURI,                         // login_totp
            ]))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func json(_ accounts: [OTPAccount]) -> String {
        let objects: [[String: Any]] = accounts.map { a in
            var d: [String: Any] = [
                "issuer": a.issuer,
                "account": a.account,
                "secret": a.secretBase32,
                "type": a.kind.rawValue,
                "algorithm": a.algorithm.rawValue,
                "digits": a.digits,
                "uri": a.otpauthURI,
            ]
            if a.kind == .totp { d["period"] = a.period } else { d["counter"] = a.counter }
            if !a.website.isEmpty { d["website"] = a.website }
            return d
        }
        guard let data = try? JSONSerialization.data(withJSONObject: objects,
                                                     options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return "[]" }
        return s + "\n"
    }

    // MARK: Writing

    /// Write as UTF-8 with no byte-order mark — Apple's importer rejects a BOM.
    static func write(_ contents: String, to url: URL) throws {
        try Data(contents.utf8).write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Destination safety

    /// Cloud-synced or otherwise replicated locations. Plaintext seeds must not land here.
    static func syncWarning(for url: URL) -> String? {
        let path = url.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        let risky: [(String, String)] = [
            ("\(home)/Library/Mobile Documents", "iCloud Drive"),
            ("\(home)/Library/CloudStorage",     "a cloud storage provider"),
            ("\(home)/Dropbox",                  "Dropbox"),
            ("\(home)/Google Drive",             "Google Drive"),
            ("\(home)/OneDrive",                 "OneDrive"),
            ("\(home)/Documents",                "Documents (often synced by iCloud Desktop & Documents)"),
            ("\(home)/Desktop",                  "Desktop (often synced by iCloud Desktop & Documents)"),
        ]

        for (prefix, label) in risky where path.hasPrefix(prefix) {
            return "That location is inside \(label). The file you are about to write contains "
                 + "your 2FA seeds in plaintext — anything that syncs it copies every one of them off this Mac. "
                 + "Prefer a RAM disk or an encrypted disk image."
        }
        return nil
    }

    // MARK: RAM disk

    /// A 64 MB volume that exists only in memory, so plaintext seeds never touch the SSD.
    static func createRAMDisk(named name: String = "otpferry") -> Result<URL, String> {
        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", "-nomount", "ram://131072"]   // 131072 * 512 B = 64 MB
        let outPipe = Pipe()
        attach.standardOutput = outPipe
        attach.standardError = Pipe()
        do { try attach.run() } catch { return .failure("hdiutil could not start: \(error.localizedDescription)") }
        attach.waitUntilExit()

        let device = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard attach.terminationStatus == 0, device.hasPrefix("/dev/") else {
            return .failure("Could not allocate a RAM disk.")
        }

        let format = Process()
        format.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        format.arguments = ["erasevolume", "APFS", name, device]
        format.standardOutput = Pipe()
        format.standardError = Pipe()
        do { try format.run() } catch { return .failure("diskutil could not start: \(error.localizedDescription)") }
        format.waitUntilExit()

        guard format.terminationStatus == 0 else {
            return .failure("Could not format the RAM disk.")
        }
        return .success(URL(fileURLWithPath: "/Volumes/\(name)"))
    }

    static func ejectRAMDisk(named name: String = "otpferry") -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = ["eject", "/Volumes/\(name)"]
        p.standardOutput = Pipe()
        let err = Pipe()
        p.standardError = err
        do { try p.run() } catch { return error.localizedDescription }
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            return String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }
}
