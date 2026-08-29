import SwiftUI
import AppKit
import UniformTypeIdentifiers

func copyToPasteboard(_ s: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(s, forType: .string)
}

// MARK: - Shell

struct ContentView: View {
    @EnvironmentObject var vault: Vault
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(tab: $tab)
            Divider()
            TabView(selection: $tab) {
                ImportView()
                    .tabItem { Label("1 · Import", systemImage: "qrcode.viewfinder") }.tag(0)
                AccountsView()
                    .tabItem { Label("2 · Accounts", systemImage: "list.bullet.rectangle") }.tag(1)
                HandoffView()
                    .tabItem { Label("3 · Hand-off", systemImage: "qrcode") }.tag(2)
                ExportView()
                    .tabItem { Label("Export files", systemImage: "square.and.arrow.up") }.tag(3)
                BitwardenView()
                    .tabItem { Label("Bitwarden CLI", systemImage: "shield.lefthalf.filled") }.tag(4)
            }
            .padding(12)
            MessageLog()
        }
        .frame(minWidth: 1020, idealWidth: 1200, minHeight: 660, idealHeight: 760)
        .onAppear { vault.applyScreenCapturePolicyNow() }
    }
}

struct HeaderBar: View {
    @EnvironmentObject var vault: Vault
    @Binding var tab: Int
    @State private var confirmWipe = false

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "arrow.left.arrow.right.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("OTP Ferry").font(.headline)
                Text("Google Authenticator → Apple Passwords & Bitwarden")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Spacer()

            if !vault.accounts.isEmpty {
                ProgressPill(label: "Apple", done: vault.appleDone, total: vault.accounts.count)
                ProgressPill(label: "Bitwarden", done: vault.bitwardenDone, total: vault.accounts.count)

                if vault.idleWipeEnabled {
                    let s = vault.idleSecondsRemaining
                    Label("\(s / 60):\(String(format: "%02d", s % 60))", systemImage: "timer")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(s < 60 ? .orange : .secondary)
                        .help("Decoded secrets are cleared from memory after \(vault.idleWipeMinutes) idle minutes.")
                }

                Button(role: .destructive) { confirmWipe = true } label: {
                    Label("Wipe", systemImage: "trash")
                }
                .help("Clear every decoded secret from memory now.")
            }

            SettingsMenu()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .confirmationDialog("Clear all decoded secrets from memory?",
                            isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("Wipe now", role: .destructive) { vault.wipe() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will have to re-scan the export QR codes from Google Authenticator to continue.")
        }
    }
}

struct ProgressPill: View {
    let label: String
    let done: Int
    let total: Int

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: done == total && total > 0 ? "checkmark.circle.fill" : "circle.dotted")
                .foregroundStyle(done == total && total > 0 ? .green : .secondary)
            Text("\(label) \(done)/\(total)").font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
    }
}

struct SettingsMenu: View {
    @EnvironmentObject var vault: Vault

    var body: some View {
        Menu {
            Toggle("Hide window from screen recording", isOn: $vault.blockScreenCapture)
            Toggle("Reveal secrets in the account list", isOn: $vault.revealSecrets)
            Divider()
            Toggle("Auto-wipe when idle", isOn: $vault.idleWipeEnabled)
            Picker("Idle timeout", selection: $vault.idleWipeMinutes) {
                Text("2 minutes").tag(2)
                Text("5 minutes").tag(5)
                Text("10 minutes").tag(10)
                Text("30 minutes").tag(30)
            }
            .disabled(!vault.idleWipeEnabled)
            Divider()
            Button("Clear message log") { vault.clearMessages() }
        } label: {
            Label("Settings", systemImage: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

struct MessageLog: View {
    @EnvironmentObject var vault: Vault
    @State private var expanded = true

    var body: some View {
        if !vault.messages.isEmpty {
            Divider()
            DisclosureGroup(isExpanded: $expanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(vault.messages) { m in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Image(systemName: m.symbol).foregroundStyle(m.tint)
                                Text(m.text).font(.caption)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 110)
            } label: {
                HStack {
                    Text("Activity").font(.caption.weight(.semibold))
                    if let first = vault.messages.first, !expanded {
                        Text(first.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.background.secondary)
        }
    }
}

// MARK: - 1 · Import

struct ImportView: View {
    @EnvironmentObject var vault: Vault
    @State private var pasteText = ""
    @State private var dropTargeted = false

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Bring in the export QR codes").font(.title3.weight(.semibold))

                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.5))
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(dropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                    )
                    .frame(height: 180)
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 30)).foregroundStyle(.secondary)
                            Text("Drop screenshots or photos of the export QR codes")
                                .font(.callout)
                            Text("Several codes in one image is fine. A .txt of otpauth URIs works too.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding()
                    }
                    .dropDestination(for: URL.self) { urls, _ in
                        vault.ingest(fileURLs: urls)
                        return true
                    } isTargeted: { dropTargeted = $0 }

                HStack(spacing: 10) {
                    Button { vault.ingestPasteboard() } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .keyboardShortcut("v", modifiers: .command)
                    .help("Read a QR image or otpauth text from the clipboard.")

                    Button { vault.captureRegion() } label: {
                        Label("Capture region", systemImage: "viewfinder.rectangular")
                    }
                    .help("Drag a box around a QR code on screen. Needs Screen Recording permission.")

                    Button { openFiles() } label: {
                        Label("Choose files…", systemImage: "folder")
                    }
                    Spacer()
                }

                Divider().padding(.vertical, 2)

                Text("Or paste the raw URIs").font(.headline)
                Text("One per line. Accepts otpauth-migration://, plain otpauth://, or a bare base64 payload.")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $pasteText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 70, maxHeight: 130)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))

                HStack {
                    Button("Decode") {
                        vault.ingest(text: pasteText)
                        pasteText = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Clear") { pasteText = "" }
                        .disabled(pasteText.isEmpty)
                    Spacer()
                    if !vault.accounts.isEmpty {
                        Label("\(vault.accounts.count) loaded", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green).font(.callout)
                    }
                }

                Spacer(minLength: 0)
            }

            ImportGuide()
                .frame(width: 320)
        }
    }

    private func openFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = QRCode.imageContentTypes + [.plainText, .text]
        panel.message = "Choose screenshots of the Google Authenticator export QR codes."
        if panel.runModal() == .OK { vault.ingest(fileURLs: panel.urls) }
    }
}

struct ImportGuide: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Getting the codes out").font(.headline)

                GuideStep(n: 1, text: "In Google Authenticator, open the menu and choose **Transfer accounts ▸ Export accounts**.")
                GuideStep(n: 2, text: "Select every account, then tap Next. With more than about ten accounts you get several QR codes — page through all of them.")
                GuideStep(n: 3, text: "**On iPhone**, screenshot each QR and AirDrop the images here. **On Android**, the app blocks screenshots, so photograph the screen with a second device and transfer the photos.")
                GuideStep(n: 4, text: "Drop the images on the left. Overlapping codes are de-duplicated automatically.")

                Divider()

                Label {
                    Text("Nothing is written to disk unless you explicitly export. Everything lives in memory and is wiped when you quit.")
                        .font(.caption)
                } icon: {
                    Image(systemName: "lock.shield").foregroundStyle(.green)
                }

                Label {
                    Text("Keep the accounts in Google Authenticator until you have verified the codes match in both new homes.")
                        .font(.caption)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .padding(14)
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct GuideStep: View {
    let n: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)")
                .font(.caption2.weight(.bold))
                .frame(width: 17, height: 17)
                .background(.tint, in: Circle())
                .foregroundStyle(.white)
            Text(.init(text)).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 2 · Accounts

struct AccountsView: View {
    @EnvironmentObject var vault: Vault

    var body: some View {
        if vault.accounts.isEmpty {
            EmptyState(symbol: "list.bullet.rectangle",
                       title: "No accounts decoded yet",
                       detail: "Import your export QR codes on the first tab.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Compare these codes against Google Authenticator before you delete anything.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Reveal secrets", isOn: $vault.revealSecrets).toggleStyle(.switch)
                }
                List {
                    Section {
                        ForEach($vault.accounts) { $a in
                            AccountRow(account: $a)
                        }
                        .onDelete { vault.accounts.remove(atOffsets: $0) }
                    } header: {
                        AccountHeader()
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

struct AccountHeader: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("Service").frame(width: 150, alignment: .leading)
            Text("Account").frame(width: 170, alignment: .leading)
            Text("Website").frame(width: 150, alignment: .leading)
            Text("Live code").frame(width: 110, alignment: .leading)
            Text("Secret").frame(minWidth: 90, alignment: .leading)
            Spacer(minLength: 0)
            Text("").frame(width: 20)
            Text("").frame(width: 26)
            Text("Apple").frame(width: 44)
            Text("BW").frame(width: 36)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
    }
}

struct AccountRow: View {
    @EnvironmentObject var vault: Vault
    @Binding var account: OTPAccount

    var body: some View {
        HStack(spacing: 8) {
            // Editable, because splitting "Issuer:account" out of a Google Authenticator
            // label is a heuristic and you get the final say.
            TextField("Service", text: $account.issuer)
                .textFieldStyle(.roundedBorder).font(.caption)
                .frame(width: 150)

            TextField("account", text: $account.account)
                .textFieldStyle(.roundedBorder).font(.caption)
                .frame(width: 170)

            TextField("example.com", text: $account.website)
                .textFieldStyle(.roundedBorder).font(.caption)
                .frame(width: 150)

            LiveCode(account: account)
                .frame(width: 110, alignment: .leading)

            Group {
                if vault.revealSecrets {
                    Text(account.secretBase32)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                } else {
                    Text(String(repeating: "•", count: 16))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 90, alignment: .leading)

            Spacer(minLength: 0)

            Group {
                if account.quirks.isEmpty {
                    Color.clear
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help("Non-default parameters: " + account.quirks.joined(separator: ", ")
                              + ". The target app must honour these or the codes will not match.")
                }
            }
            .frame(width: 20)

            Menu {
                Button("Copy setup key (Base32)") { copyToPasteboard(account.secretBase32) }
                Button("Copy otpauth:// URI") { copyToPasteboard(account.otpauthURI) }
                Button("Copy current code") { copyToPasteboard(OTPGenerator.code(for: account, at: vault.now)) }
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .menuStyle(.borderlessButton).fixedSize().frame(width: 26)

            Toggle("", isOn: $account.doneApple).labelsHidden().toggleStyle(.checkbox)
                .frame(width: 44).help("Added to Apple Passwords")
            Toggle("", isOn: $account.doneBitwarden).labelsHidden().toggleStyle(.checkbox)
                .frame(width: 36).help("Added to Bitwarden")
        }
        .padding(.vertical, 3)
    }
}

struct LiveCode: View {
    @EnvironmentObject var vault: Vault
    let account: OTPAccount

    var body: some View {
        let code = OTPGenerator.code(for: account, at: vault.now)
        let remaining = OTPGenerator.secondsRemaining(for: account, at: vault.now)
        let fraction = account.kind == .totp
            ? Double(remaining) / Double(max(account.period, 1)) : 1.0

        HStack(spacing: 7) {
            Text(formatted(code))
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .foregroundStyle(remaining <= 5 && account.kind == .totp ? .orange : .primary)
            if account.kind == .totp {
                ZStack {
                    Circle().stroke(.quaternary, lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(remaining <= 5 ? Color.orange : Color.accentColor,
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 15, height: 15)
            } else {
                Image(systemName: "number").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .help(account.kind == .totp ? "\(remaining)s left in this window" : "HOTP, counter \(account.counter)")
    }

    private func formatted(_ code: String) -> String {
        guard code.count == 6 || code.count == 8 else { return code }
        let mid = code.index(code.startIndex, offsetBy: code.count / 2)
        return "\(code[code.startIndex ..< mid]) \(code[mid...])"
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.medium))
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
