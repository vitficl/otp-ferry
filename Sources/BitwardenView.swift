import SwiftUI
import AppKit

@MainActor
final class BitwardenController: ObservableObject {
    @Published var binary: String?
    @Published var sessionKey = ""
    @Published var status: BWStatus = .unknown
    @Published var statusDetail = ""
    @Published var items: [BWItem] = []
    @Published var matches: [BWMatch] = []
    @Published var busy = false
    @Published var busyLabel = ""

    func detect() {
        binary = BitwardenCLI.locate()
    }

    func refreshStatus() async {
        guard let bin = binary else { return }
        busy = true; busyLabel = "Checking bw…"
        defer { busy = false }
        let key = sessionKey
        let (s, detail) = await Task.detached { BitwardenCLI.status(session: key, binary: bin) }.value
        status = s
        statusDetail = detail
    }

    func loadVault(accounts: [OTPAccount], vault: Vault) async {
        guard let bin = binary else { return }
        guard !sessionKey.isEmpty else {
            vault.say(.warning, "Paste a session key first.")
            return
        }
        busy = true; busyLabel = "Reading the vault…"
        defer { busy = false }

        let key = sessionKey
        let result = await Task.detached { BitwardenCLI.listItems(session: key, binary: bin) }.value
        switch result {
        case .failure(let e):
            vault.say(.error, "bw list items failed: \(e)")
        case .success(let loaded):
            items = loaded
            matches = BitwardenCLI.buildMatches(accounts: accounts, items: loaded)
            let auto = matches.filter { $0.chosen != nil }.count
            vault.say(.success, "Read \(loaded.count) login item\(loaded.count == 1 ? "" : "s"). "
                              + "Matched \(auto) of \(accounts.count) automatically — review before applying.")
        }
    }

    func apply(vault: Vault) async {
        guard let bin = binary, !sessionKey.isEmpty else { return }
        busy = true; busyLabel = "Writing to Bitwarden…"
        defer { busy = false; busyLabel = "" }

        let key = sessionKey
        var succeeded = 0
        var failed = 0

        for index in matches.indices where matches[index].enabled {
            let match = matches[index]
            let account = match.account
            let totp = account.otpauthURI
            busyLabel = "Writing \(account.displayTitle)…"

            let outcome: Result<Void, String>
            if let target = match.chosen {
                let id = target.id
                outcome = await Task.detached {
                    BitwardenCLI.setTOTP(itemID: id, totp: totp, session: key, binary: bin)
                }.value
            } else {
                outcome = await Task.detached {
                    BitwardenCLI.createItem(account, session: key, binary: bin)
                }.value
            }

            switch outcome {
            case .success:
                matches[index].result = match.chosen == nil
                    ? "Created a new item"
                    : "Updated \(match.chosen?.name ?? "item")"
                matches[index].failed = false
                matches[index].enabled = false
                succeeded += 1
                if let i = vault.accounts.firstIndex(where: { $0.id == account.id }) {
                    vault.accounts[i].doneBitwarden = true
                }
            case .failure(let e):
                matches[index].result = e
                matches[index].failed = true
                failed += 1
            }
        }

        if succeeded > 0 { vault.say(.success, "Bitwarden: \(succeeded) item\(succeeded == 1 ? "" : "s") written.") }
        if failed > 0 { vault.say(.error, "Bitwarden: \(failed) write\(failed == 1 ? "" : "s") failed — see the rows below.") }
        vault.touch()
    }
}

struct BitwardenView: View {
    @EnvironmentObject var vault: Vault
    @StateObject private var bw = BitwardenController()
    @State private var confirmApply = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if bw.binary == nil {
                BitwardenMissing(controller: bw)
            } else {
                connectionBar
                Divider()
                if bw.matches.isEmpty {
                    EmptyState(symbol: "shield.lefthalf.filled",
                               title: "Vault not loaded",
                               detail: vault.accounts.isEmpty
                                   ? "Import your export QR codes first, then unlock and load the vault."
                                   : "Paste a session key and choose Load vault to see proposed merges.")
                } else {
                    matchList
                    applyBar
                }
            }
        }
        .onAppear { bw.detect() }
        .overlay {
            if bw.busy {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(bw.busyLabel).font(.caption)
                }
                .padding(22)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    // MARK: Connection

    private var connectionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "terminal").foregroundStyle(.secondary)
                Text(bw.binary ?? "").font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                statusBadge
                Spacer()
            }

            Text("This app never asks for your master password. Unlock in Terminal and paste the short-lived session key it prints.")
                .font(.caption).foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Text("bw unlock --raw")
                    .font(.system(.caption, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                Button {
                    copyToPasteboard("bw unlock --raw")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy the command")
                Spacer()
            }

            HStack(spacing: 8) {
                SecureField("Paste the BW_SESSION key here", text: $bw.sessionKey)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 460)
                Button("Check") { Task { await bw.refreshStatus() } }
                    .disabled(bw.sessionKey.isEmpty)
                Button("Load vault") {
                    Task { await bw.loadVault(accounts: vault.accounts, vault: vault) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(bw.sessionKey.isEmpty || vault.accounts.isEmpty)
                Spacer()
            }
        }
    }

    private var statusBadge: some View {
        let (text, color): (String, Color) = {
            switch bw.status {
            case .unlocked:        return (bw.statusDetail.isEmpty ? "unlocked" : "unlocked · \(bw.statusDetail)", .green)
            case .locked:          return ("locked — run bw unlock", .orange)
            case .unauthenticated: return ("not logged in — run bw login", .red)
            case .unknown:         return ("status unknown", .secondary)
            }
        }()
        return Text(text)
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: Matches

    private var matchList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Proposed writes").font(.headline)
                Spacer()
                Button("Select all") { for i in bw.matches.indices { bw.matches[i].enabled = true } }
                    .buttonStyle(.link).font(.caption)
                Button("Select none") { for i in bw.matches.indices { bw.matches[i].enabled = false } }
                    .buttonStyle(.link).font(.caption)
            }
            Text("Each write fetches the item, sets only login.totp, and saves it back. No other field is touched.")
                .font(.caption).foregroundStyle(.secondary)

            List {
                ForEach($bw.matches) { $match in
                    BitwardenMatchRow(match: $match)
                }
            }
            .listStyle(.inset)
        }
    }

    private var applyBar: some View {
        HStack {
            let count = bw.matches.filter(\.enabled).count
            let creating = bw.matches.filter { $0.enabled && $0.chosen == nil }.count

            Text("\(count) selected" + (creating > 0 ? " · \(creating) would create a new item" : ""))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button {
                confirmApply = true
            } label: {
                Label("Apply to Bitwarden", systemImage: "arrow.up.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(count == 0 || bw.busy)
        }
        .confirmationDialog("Write \(bw.matches.filter(\.enabled).count) verification code\(bw.matches.filter(\.enabled).count == 1 ? "" : "s") to your Bitwarden vault?",
                            isPresented: $confirmApply, titleVisibility: .visible) {
            Button("Write to vault") { Task { await bw.apply(vault: vault) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This changes your real vault and syncs to Bitwarden's servers. Storing codes in the vault requires Bitwarden Premium.")
        }
    }
}

struct BitwardenMatchRow: View {
    @Binding var match: BWMatch

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: $match.enabled).labelsHidden().toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                Text(match.account.displayTitle).font(.body.weight(.medium)).lineLimit(1)
                if !match.account.account.isEmpty {
                    Text(match.account.account).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: 200, alignment: .leading)

            Image(systemName: "arrow.right").foregroundStyle(.tertiary).padding(.top, 3)

            VStack(alignment: .leading, spacing: 3) {
                Picker("", selection: $match.chosen) {
                    Text("➕ Create a new item").tag(BWItem?.none)
                    ForEach(match.candidates) { item in
                        Text(item.name + (item.subtitle.isEmpty ? "" : " — \(item.subtitle)"))
                            .tag(BWItem?.some(item))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 380)

                if let chosen = match.chosen, chosen.hasTOTP {
                    Label("This item already has a code — applying will overwrite it.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(.orange)
                }
                if match.candidates.isEmpty {
                    Text("No confident match in the vault.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let result = match.result {
                    Label(result, systemImage: match.failed ? "xmark.circle" : "checkmark.circle")
                        .font(.caption2)
                        .foregroundStyle(match.failed ? .red : .green)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }
}

struct BitwardenMissing: View {
    @ObservedObject var controller: BitwardenController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("The Bitwarden CLI is not installed", systemImage: "questionmark.folder")
                .font(.headline)
            Text("This tab patches the TOTP field of logins you already have in Bitwarden, so nothing is duplicated. It needs the `bw` command line tool.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("brew install bitwarden-cli")
                    .font(.system(.callout, design: .monospaced))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                Button { copyToPasteboard("brew install bitwarden-cli") } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
            }

            Text("Then run `bw login`, and come back. You can skip this tab entirely and use the Hand-off tab with the Bitwarden mobile app instead.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Look again") { controller.detect() }
            Spacer()
        }
        .padding(4)
    }
}
