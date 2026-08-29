import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 3 · Hand-off (per-account QR, the recommended route)

struct HandoffView: View {
    @EnvironmentObject var vault: Vault
    @State private var index = 0

    private var current: OTPAccount? {
        guard vault.accounts.indices.contains(index) else { return nil }
        return vault.accounts[index]
    }

    var body: some View {
        if vault.accounts.isEmpty {
            EmptyState(symbol: "qrcode",
                       title: "Nothing to hand off yet",
                       detail: "Import your export QR codes on the first tab.")
        } else if let account = current, let bound = vault.binding(for: account.id) {
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 12) {
                    HStack {
                        Button { step(-1) } label: { Image(systemName: "chevron.left") }
                            .disabled(index == 0)
                            .keyboardShortcut(.leftArrow, modifiers: [])
                        Spacer()
                        VStack(spacing: 1) {
                            Text(account.displayTitle).font(.headline).lineLimit(1)
                            Text("\(index + 1) of \(vault.accounts.count)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { step(1) } label: { Image(systemName: "chevron.right") }
                            .disabled(index >= vault.accounts.count - 1)
                            .keyboardShortcut(.rightArrow, modifiers: [])
                    }

                    if let image = QRCode.image(for: account.otpauthURI, points: 300) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 300, height: 300)
                            .padding(14)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
                    }

                    if !account.account.isEmpty {
                        Text(account.account).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    LiveCode(account: account)

                    if !account.quirks.isEmpty {
                        Label("Non-default: \(account.quirks.joined(separator: ", "))",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }

                    HStack(spacing: 10) {
                        Toggle(isOn: bound.doneApple) { Label("Apple", systemImage: "applelogo") }
                            .toggleStyle(.button)
                        Toggle(isOn: bound.doneBitwarden) { Label("Bitwarden", systemImage: "shield") }
                            .toggleStyle(.button)
                    }

                    Button {
                        copyToPasteboard(account.secretBase32)
                        vault.say(.info, "Setup key for \(account.displayTitle) copied. Clear your clipboard afterwards.")
                    } label: {
                        Label("Copy setup key instead", systemImage: "key")
                    }
                    .buttonStyle(.link).font(.caption)
                }
                .frame(width: 360)

                HandoffGuide()
            }
            .onChange(of: vault.accounts.count) { _, newValue in
                if index >= newValue { index = max(0, newValue - 1) }
            }
        } else {
            EmptyState(symbol: "qrcode", title: "Out of range", detail: "Pick another account.")
                .onAppear { index = 0 }
        }
    }

    private func step(_ delta: Int) {
        index = max(0, min(vault.accounts.count - 1, index + delta))
        vault.touch()
    }
}

struct HandoffGuide: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("This is the route to prefer", systemImage: "star.fill")
                    .font(.headline).foregroundStyle(.tint)
                Text("Scanning merges the code into the login you already have. The CSV exports cannot do that — they only ever create new entries.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                Text("Apple Passwords").font(.headline)
                GuideStep(n: 1, text: "On iPhone or Mac, open Passwords and find the entry for this service.")
                GuideStep(n: 2, text: "Tap **Set Up Verification Code ▸ Scan QR Code** and point the camera at this window.")
                GuideStep(n: 3, text: "No camera handy? Use **Enter Setup Key** and paste the key from the button on the left.")

                Divider()

                Text("Bitwarden").font(.headline)
                GuideStep(n: 1, text: "In the Bitwarden mobile app, edit the matching login item.")
                GuideStep(n: 2, text: "Tap the camera icon beside **Authenticator key** and scan this code.")
                GuideStep(n: 3, text: "Storing codes in the vault needs Bitwarden Premium. Without it, use the free Bitwarden Authenticator app, or the CLI tab if you do have Premium.")

                Divider()

                Label {
                    Text("Both scans done before you move on — then verify the six digits match Google Authenticator.")
                        .font(.caption)
                } icon: {
                    Image(systemName: "checkmark.circle").foregroundStyle(.green)
                }

                Label {
                    Text("The QR on screen is the secret itself. Keep the window off any screen share; the setting is on by default.")
                        .font(.caption)
                } icon: {
                    Image(systemName: "eye.slash").foregroundStyle(.orange)
                }
            }
            .padding(16)
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Export files

struct ExportView: View {
    @EnvironmentObject var vault: Vault
    @State private var format: ExportFormat = .applePasswords

    private var contents: String { Exporter.build(format, from: vault.accounts) }

    var body: some View {
        if vault.accounts.isEmpty {
            EmptyState(symbol: "square.and.arrow.up",
                       title: "Nothing to export",
                       detail: "Import your export QR codes on the first tab.")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Format", selection: $format) {
                    ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                Text(format.blurb).font(.caption).foregroundStyle(.secondary)

                if format.createsDuplicates {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("This import creates new entries — it does not merge into your existing logins.")
                                .font(.caption.weight(.semibold))
                            Text(format == .applePasswords
                                 ? "Rows carry no password, which Apple's importer may also reject. For logins you already store, the Hand-off tab is the reliable route."
                                 : "For logins you already store, use the Hand-off tab or the Bitwarden CLI tab, which patch the existing item in place.")
                                .font(.caption)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .padding(10)
                    .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }

                Text("Preview").font(.headline)
                ScrollView([.horizontal, .vertical]) {
                    Text(previewText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: .infinity)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 10) {
                    Button {
                        save()
                    } label: {
                        Label("Save \(format.filename)…", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)

                    Button { copyToPasteboard(contents) } label: {
                        Label("Copy to clipboard", systemImage: "doc.on.doc")
                    }

                    Spacer()

                    Button {
                        switch Exporter.createRAMDisk() {
                        case .success(let url):
                            vault.say(.success, "RAM disk mounted at \(url.path). Save here — it never touches the SSD, and ejecting destroys it.")
                        case .failure(let e):
                            vault.say(.error, e)
                        }
                    } label: {
                        Label("Mount RAM disk", systemImage: "memorychip")
                    }
                    .help("A 64 MB in-memory volume at /Volumes/otpferry for plaintext seeds.")

                    Button {
                        if let e = Exporter.ejectRAMDisk() {
                            vault.say(.warning, "Could not eject: \(e)")
                        } else {
                            vault.say(.success, "RAM disk ejected — its contents are gone.")
                        }
                    } label: {
                        Label("Eject", systemImage: "eject")
                    }
                }
            }
        }
    }

    private var previewText: String {
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count <= 40 { return contents }
        return lines.prefix(40).joined(separator: "\n")
             + "\n… \(lines.count - 40) more line\(lines.count - 40 == 1 ? "" : "s")"
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = format.filename
        panel.allowedContentTypes = format == .json ? [.json]
                                  : (format == .otpauthList ? [.plainText] : [.commaSeparatedText])
        panel.message = "These seeds are plaintext. Prefer a RAM disk or an encrypted disk image."
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if let warning = Exporter.syncWarning(for: url) {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "That folder may sync to the cloud"
            alert.informativeText = warning
            alert.addButton(withTitle: "Save anyway")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                vault.say(.info, "Export cancelled.")
                return
            }
            vault.say(.warning, "Wrote plaintext seeds to a possibly-synced folder. Delete the file as soon as the import is done.")
        }

        do {
            try Exporter.write(contents, to: url)
            vault.say(.success, "Wrote \(url.lastPathComponent) (mode 600). Delete it once the import is verified.")
        } catch {
            vault.say(.error, "Could not write the file: \(error.localizedDescription)")
        }
        vault.touch()
    }
}
