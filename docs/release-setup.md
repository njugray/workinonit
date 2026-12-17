# Release Signing, Notarization & Sparkle 2 Setup Guide

This guide walks through the one-time setup required for automated signed, notarized macOS releases with Sparkle 2 auto-updates via [`.github/workflows/release.yml`](../.github/workflows/release.yml).

Bundle Identifier: `io.github.njugray.workinonit`

## 1. Create and Export a Developer ID Application Certificate

1. Open **Keychain Access** on your Mac → **Certificate Assistant** → **Request a Certificate From a Certificate Authority…**
   - Enter your email, leave CA Email empty, choose **Saved to disk**, and save the `.certSigningRequest` file.
2. Open [Apple Developer Certificates](https://developer.apple.com/account/resources/certificates/add):
   - Select **Developer ID Application** (under *Software*) and upload the `.certSigningRequest`.
   - Download the generated `.cer` file and double-click it to import it into your **login** Keychain.
3. In **Keychain Access** → **login** → **My Certificates**:
   - Find **Developer ID Application: Your Name (TEAMID)**, right-click → **Export…**
   - Save as `DeveloperID.p12` with a strong export password.
4. Encode the `.p12` to Base64 (copy to clipboard):
   ```bash
   base64 -i DeveloperID.p12 | pbcopy
   ```

## 2. Create an App Store Connect API Key (for Notarization)

1. Open [App Store Connect → Users and Access → Integrations → App Store Connect API](https://appstoreconnect.apple.com/access/integrations/api).
2. Click **+** to generate a new **Team Key** (role: **Developer** or **Admin** is sufficient for notarization).
3. Record the **Issuer ID** (UUID at top of page) and the new **Key ID** (10 characters).
4. Download the `AuthKey_<KEY_ID>.p8` file (only downloadable once) and Base64-encode it:
   ```bash
   base64 -i AuthKey_<KEY_ID>.p8 | pbcopy
   ```

## 3. Generate a Sparkle 2 EdDSA Key Pair

On your Mac, download Sparkle `2.10.1` tools and generate an Ed25519 key pair:

```bash
mkdir -p /tmp/sparkle-tools
curl -fsSL https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz \
  | tar -xJ -C /tmp/sparkle-tools

# 1) Generate key pair in your Keychain and print the PUBLIC key (<string>...</string>)
/tmp/sparkle-tools/bin/generate_keys

# 2) Export the PRIVATE key to copy into GitHub Secrets, then delete the temp file
/tmp/sparkle-tools/bin/generate_keys -x /tmp/sparkle_ed_private.key
cat /tmp/sparkle_ed_private.key
rm -f /tmp/sparkle_ed_private.key
```

> Keep the private key secret and backed up securely (e.g., in a password manager). The **public key** is safe to commit into `version.env` (`SPARKLE_PUBLIC_ED_KEY=...`) or set as a GitHub Repository Variable.

## 4. Configure GitHub Repository Secrets & Variables

Open your repository on GitHub → **Settings** → **Secrets and variables** → **Actions**:

### Repository Secrets

| Secret Name | Value |
| --- | --- |
| `DEVELOPER_ID_CERT_BASE64` | Base64 string of `DeveloperID.p12` |
| `DEVELOPER_ID_CERT_PASSWORD` | Password set when exporting `DeveloperID.p12` |
| `APPLE_API_KEY_BASE64` | Base64 string of `AuthKey_<KEY_ID>.p8` |
| `APPLE_API_KEY_ID` | 10-character App Store Connect Key ID |
| `APPLE_API_ISSUER_ID` | App Store Connect Issuer ID (UUID) |
| `SPARKLE_ED_PRIVATE_KEY` | Raw text exported by `generate_keys -x` |

### Public Key (pick either option)

- **Option A (recommended)**: Paste the Sparkle public key directly into `SPARKLE_PUBLIC_ED_KEY=...` in [`version.env`](../version.env) and commit it so local signed builds and CI share the exact same key.
- **Option B**: Add a Repository Variable named `SPARKLE_PUBLIC_ED_KEY` under **Settings → Secrets and variables → Actions → Variables**.

## 5. Cutting a Release

Push a semantic version tag (e.g., `v0.4.0`):

```bash
git tag v0.4.0
git push origin v0.4.0
```

GitHub Actions will automatically run tests, build and sign `WorkinOnIt.app`, notarize and staple it with Apple, generate `appcast.xml`, and publish the GitHub Release. Users on any signed Sparkle-enabled build will then receive automatic update checks from:

```text
https://github.com/njugray/workinonit/releases/latest/download/appcast.xml
```
