# OTP Ferry

[![build and test](https://github.com/vitficl/otp-ferry/actions/workflows/ci.yml/badge.svg)](https://github.com/vitficl/otp-ferry/actions/workflows/ci.yml)

A small native macOS app that moves your 2FA codes out of Google Authenticator and
into **Apple Passwords** and **Bitwarden**.

Decodes the export QR fully offline, shows live codes so you can check they match before
you delete anything, then hands each account over by QR scan or CSV. No dependencies, no
network access, and nothing touches disk unless you explicitly export.

![Walking through an import and a hand-off](docs/screenshots/demo.gif)

## Install

There is no binary to download — you build it from source. For a tool that handles your 2FA
secrets that is rather the point: there is nothing to trust but the code in front of you.

Needs macOS 14 or later and the Xcode **Command Line Tools**. Full Xcode is not required,
and there are no packages to fetch.

```bash
xcode-select --install
```

```bash
git clone https://github.com/vitficl/otp-ferry.git
```

```bash
cd otp-ferry && ./build.sh && open "build/OTP Ferry.app"
```

A locally built app carries no quarantine flag, so it opens with no Gatekeeper prompt.

Before trusting it with anything, check the crypto and parsing against the published RFC
test vectors yourself:

```bash
./test.sh
```

## What it does

**1 · Import** — drop screenshots or photos of the Google Authenticator export QR codes.
Decodes the `otpauth-migration://` protobuf payload entirely offline. Also accepts pasted
URIs, a clipboard image, or an interactive screen-region grab. Overlapping codes are
de-duplicated.

**2 · Accounts** — every decoded account with a **live code and countdown**, so you can
compare against Google Authenticator before you delete anything. Service, account name and
website are all editable; non-default parameters (SHA256, 8 digits, HOTP counters) are
flagged, because a target app that ignores them will generate wrong codes.

**3 · Hand-off** — *the route to prefer.* Shows one big QR per account. Scan it with Apple
Passwords (`Set Up Verification Code ▸ Scan QR Code`) and with the Bitwarden mobile app
(camera icon beside `Authenticator key`). This **merges into the login you already have**.
Tick off each account as you go.

**Export files** — Apple Passwords CSV (`Title,URL,Username,Password,Notes,OTPAuth`,
UTF-8 without BOM), Bitwarden CSV (the 11-column format with `login_totp`), a plain
otpauth:// list, or JSON. Warns before writing plaintext seeds into any cloud-synced
folder, and can mount a 64 MB RAM disk so they never touch the SSD.

**Bitwarden CLI** — detects `bw`, matches each decoded account against your existing vault
items by name, username and URL, and patches **only** `login.totp` on the items you
approve. No duplicates. Review every proposed write before applying.

## Screenshots

**Import** — drop screenshots or photos of the export QR codes, or paste the raw URIs.

![The import tab](docs/screenshots/import.png)

**Accounts** — live codes with countdowns, so you can check they match Google Authenticator
before deleting anything. Service, account and website are all editable, and non-default
parameters are flagged.

![The accounts tab](docs/screenshots/accounts.png)

**Hand-off** — one account at a time as a QR, scanned straight into Apple Passwords and
Bitwarden. This merges into the login you already have, which the CSV exports cannot do.

![The hand-off tab](docs/screenshots/handoff.png)

All screenshots show generated test data. The accounts and secrets are the public RFC 4226
and RFC 6238 test vectors, not real ones.

## Two things worth knowing

**CSV import creates new entries — it never merges.** Both Apple and Bitwarden work this
way. Apple's importer is also unreliable for rows with no password. If the login already
exists in the target, use the Hand-off tab or the Bitwarden CLI tab instead.

**Bitwarden's in-vault TOTP is a Premium feature.** Free accounts cannot store an
authenticator key at all. Without Premium, use the separate free Bitwarden Authenticator
app. The CLI tab surfaces Bitwarden's own error if it refuses the write.

## Security posture

- Secrets live in memory only. Nothing is persisted, cached, or logged.
- The window is excluded from screen recording by default (the QR *is* the secret), so
  screenshots and screen shares silently omit it. Turn it off in **Settings ▸ Hide window
  from screen recording** if you need to capture the window.
- Auto-wipe after 10 idle minutes, plus a Wipe button; seed bytes are scrubbed on release.
- **It never asks for your Bitwarden master password.** You run `bw unlock --raw` yourself
  and paste the short-lived session key.
- Exports are written mode 600, with a warning if the destination looks cloud-synced.
- No network code of any kind. The only subprocesses are `bw`, `screencapture`, `hdiutil`
  and `diskutil`.

Keep the accounts in Google Authenticator until you have verified the codes match in both
new homes, and check you still hold recovery codes for each service.

Consider whether you want a given second factor sitting in the same vault as the password —
for your highest-value accounts, a genuinely separate store or a hardware key is stronger.

## Verified against

`./test.sh` runs 129 checks against the compiled code:

- **RFC 4226** HOTP vectors, counters 0–9.
- **RFC 6238** TOTP vectors for SHA1, SHA256 and SHA512 at all six reference timestamps.
- **Migration payloads** built by `Tools/makefixture.swift`, covering issuer-set and
  issuer-absent entries, HOTP counters, SHA256 with 8 digits, multi-account batches, and
  labels containing colons.
- QR generate → detect round trip, otpauth URI round trip through awkward labels, CSV
  shape and escaping, sync-folder guard, and Bitwarden match scoring including a
  no-false-positive case.

The fixture is generated rather than borrowed, so the repository carries no third-party
material. To keep that from becoming a self-round-trip that would hide a shared bug in the
encoder and decoder, the generated payloads were read back by an independent
implementation — [`scito/extract_otp_secrets`](https://github.com/scito/extract_otp_secrets)
— which reported identical names, secrets, types and counters:

```bash
uvx --from "git+https://github.com/scito/extract_otp_secrets" \
  extract_otp_secrets Tests/fixtures/migration_export.txt
```

That tool is GPL-3.0 and is only ever *run*, never copied into this repository.

## Scope

This deliberately does one job. It is not an authenticator: it decodes, verifies and hands
off, then wipes. Things it will not do, and why:

- **Write directly into Apple Passwords.** There is no public API for adding a credential
  or a verification code. QR scanning and CSV import are the only routes Apple offers.
- **Sync, back up, or phone home.** No network code exists in the app.
- **Store your Bitwarden master password.** It takes a session key you generate yourself.

Issues and pull requests are welcome, particularly for other authenticator export formats
(Aegis, 2FAS, Authy) — the decoder in `Sources/Core.swift` is the place to add them.

## License

MIT. See [LICENSE](LICENSE).

## Layout

```
Sources/Core.swift          Base32, protobuf reader, model, RFC 4226/6238, URI decoding
Sources/QRCode.swift        CoreImage generation, Vision detection, screen capture
Sources/Exporters.swift     CSV/JSON builders, sync-folder guard, RAM disk
Sources/BitwardenCLI.swift  bw driver, vault matching, in-place TOTP patch
Sources/Vault.swift         In-memory store, ingest, wipe, idle timer
Sources/Views*.swift        SwiftUI interface
Tests/main.swift            Verification suite
Tools/makefixture.swift     Protobuf writer that generates the test fixture
Tools/makeicon.swift        Draws the app iconset
```
