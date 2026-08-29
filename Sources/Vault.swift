import Foundation
import AppKit
import SwiftUI

struct Message: Identifiable, Hashable {
    enum Level { case info, warning, error, success }
    let id = UUID()
    let level: Level
    let text: String

    var symbol: String {
        switch level {
        case .info:    return "info.circle"
        case .warning: return "exclamationmark.triangle"
        case .error:   return "xmark.octagon"
        case .success: return "checkmark.circle"
        }
    }

    var tint: Color {
        switch level {
        case .info:    return .secondary
        case .warning: return .orange
        case .error:   return .red
        case .success: return .green
        }
    }
}

@MainActor
final class Vault: ObservableObject {

    @Published var accounts: [OTPAccount] = []
    @Published var messages: [Message] = []

    // preferences, session-scoped on purpose — nothing about this app is persisted
    @Published var revealSecrets = false
    @Published var blockScreenCapture = true { didSet { applyScreenCapturePolicy() } }
    @Published var idleWipeEnabled = true
    @Published var idleWipeMinutes = 10

    @Published private(set) var lastActivity = Date()
    @Published var now = Date()

    private var ticker: Timer?

    init() {
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        now = Date()
        guard idleWipeEnabled, !accounts.isEmpty else { return }
        if now.timeIntervalSince(lastActivity) > Double(idleWipeMinutes) * 60 {
            wipe(reason: "Idle for \(idleWipeMinutes) minutes — decoded secrets were cleared automatically.")
        }
    }

    func touch() { lastActivity = Date() }

    var idleSecondsRemaining: Int {
        guard idleWipeEnabled, !accounts.isEmpty else { return 0 }
        let deadline = Double(idleWipeMinutes) * 60
        return max(0, Int(deadline - now.timeIntervalSince(lastActivity)))
    }

    // MARK: Messages

    func say(_ level: Message.Level, _ text: String) {
        messages.insert(Message(level: level, text: text), at: 0)
        if messages.count > 40 { messages.removeLast(messages.count - 40) }
    }

    func clearMessages() { messages.removeAll() }

    // MARK: Ingest

    /// Add accounts, skipping ones already held. Returns how many were new.
    @discardableResult
    func add(_ incoming: [OTPAccount]) -> Int {
        var added = 0
        var duplicates = 0
        for var a in incoming {
            let isDuplicate = accounts.contains {
                $0.secret == a.secret && $0.issuer == a.issuer && $0.account == a.account
            }
            if isDuplicate { duplicates += 1; continue }
            if a.website.isEmpty { a.website = Vault.guessWebsite(for: a.issuer) }
            accounts.append(a)
            added += 1
        }
        if duplicates > 0 {
            say(.info, "Skipped \(duplicates) account\(duplicates == 1 ? "" : "s") already loaded — "
                     + "the export QR codes overlap, which is normal.")
        }
        touch()
        return added
    }

    func ingest(text: String) {
        let (found, errors) = OTPDecoder.decodeMany(text: text)
        for e in errors { say(.error, e) }
        guard !found.isEmpty else {
            if errors.isEmpty { say(.error, "Nothing in that text looked like an otpauth URI.") }
            return
        }
        let added = add(found)
        say(.success, "Decoded \(found.count) account\(found.count == 1 ? "" : "s"), \(added) new.")
    }

    func ingest(payloads: [String], source: String) {
        guard !payloads.isEmpty else { return }
        var all = [OTPAccount]()
        var errors = [String]()
        for p in payloads {
            do { all.append(contentsOf: try OTPDecoder.decode(text: p)) }
            catch { errors.append(error.localizedDescription) }
        }
        for e in Set(errors) { say(.error, e) }
        guard !all.isEmpty else { return }
        let added = add(all)
        say(.success, "\(source): read \(payloads.count) QR code\(payloads.count == 1 ? "" : "s"), "
                    + "\(all.count) account\(all.count == 1 ? "" : "s"), \(added) new.")
    }

    func ingest(fileURLs: [URL]) {
        var payloads = [String]()
        var unreadable = [String]()
        for url in fileURLs {
            let found = QRCode.detect(inFileAt: url)
            if found.isEmpty {
                // maybe it is a text file of exported URIs
                if let text = try? String(contentsOf: url, encoding: .utf8),
                   text.lowercased().contains("otpauth") {
                    ingest(text: text)
                    continue
                }
                unreadable.append(url.lastPathComponent)
            } else {
                payloads.append(contentsOf: found)
            }
        }
        for name in unreadable {
            say(.warning, "No QR code found in \(name). Make sure the whole code and its white margin are in frame.")
        }
        ingest(payloads: payloads, source: "Dropped files")
    }

    func ingestPasteboard() {
        let (payloads, text) = QRCode.fromPasteboard()
        if !payloads.isEmpty { ingest(payloads: payloads, source: "Pasteboard image"); return }
        if let t = text { ingest(text: t); return }
        say(.warning, "The clipboard holds neither a QR image nor otpauth text.")
    }

    func captureRegion() {
        let (payloads, error) = QRCode.captureScreenRegion()
        if let e = error { say(.warning, e) }
        ingest(payloads: payloads, source: "Screen capture")
    }

    // MARK: Wipe

    func wipe(reason: String? = nil) {
        // Best-effort scrub of the seed bytes before releasing them.
        for i in accounts.indices {
            for j in accounts[i].secret.indices { accounts[i].secret[j] = 0 }
        }
        accounts.removeAll()
        revealSecrets = false
        touch()
        say(.info, reason ?? "Cleared \u{2014} no decoded secrets remain in memory.")
    }

    // MARK: Progress

    var appleDone: Int { accounts.filter(\.doneApple).count }
    var bitwardenDone: Int { accounts.filter(\.doneBitwarden).count }

    func binding(for id: UUID) -> Binding<OTPAccount>? {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { self.accounts[index] },
            set: { self.accounts[index] = $0; self.touch() }
        )
    }

    // MARK: Helpers

    /// A plausible website for well-known issuers, so Apple Passwords can match the entry.
    static func guessWebsite(for issuer: String) -> String {
        let key = issuer.lowercased().trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return "" }
        let known: [String: String] = [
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
        if let hit = known[key] { return hit }
        for (name, site) in known where key.contains(name) { return site }
        if key.contains(".") && !key.contains(" ") { return key }
        return ""
    }

    private func applyScreenCapturePolicy() {
        for window in NSApplication.shared.windows {
            window.sharingType = blockScreenCapture ? .none : .readOnly
        }
    }

    func applyScreenCapturePolicyNow() { applyScreenCapturePolicy() }
}
