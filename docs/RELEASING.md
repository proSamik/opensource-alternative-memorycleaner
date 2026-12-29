# Releasing

`release.sh` makes a disk image that opens on any Mac without a warning. Apple has to scan (notarize) the app first, which usually takes a few minutes.

## Once per Mac

1. Join the [Apple Developer Program](https://developer.apple.com/programs/).
2. Create a **Developer ID Application** certificate: Xcode, Settings, Accounts, Manage Certificates, +. Check that it is there:
   ```sh
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```
3. Create an API key: [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api), Users and Access, Integrations, Team Keys, with the App Manager role. Put the downloaded file at `~/.appstoreconnect/private_keys/AuthKey_<key ID>.p8`. It can be downloaded only once.
4. Create `~/.appstoreconnect/release.env` with the two IDs shown on that page:
   ```sh
   ASC_KEY_ID=...
   ASC_ISSUER_ID=...
   ```
   Already have such a file under another name? Use `RELEASE_ENV=<path> ./release.sh`.

Never commit the key or this file.

## Every release

1. In `Info.plist`, raise `CFBundleShortVersionString` (the version people see) and `CFBundleVersion` (a counter).
2. Run `./test.sh`, then commit and push.
3. Run `./release.sh` to try it, or `./release.sh --upload` to also publish it as a GitHub release.

The script does these steps, in case you need one by hand:

| Step | Command |
| --- | --- |
| Build for Apple silicon and Intel, sign with hardened runtime and a timestamp | `ARCHS="arm64 x86_64" SIGN_ID="Developer ID Application" ./build.sh` |
| Send to Apple and wait | `xcrun notarytool submit <file> --key <p8> --key-id <ID> --issuer <ID> --wait` |
| Attach the approval, so it also opens offline | `xcrun stapler staple <app or dmg>` |
| Check as a user's Mac would | `spctl -a -vv <app>` must say `source=Notarized Developer ID` |

The app and the disk image are both notarized, so the app still has its approval after it is copied out.

## If it fails

- **Status Invalid:** the script prints Apple's log, which names the file and the reason.
- **"no identity found":** the certificate or its private key is not in this Mac's keychain.
- **"ambiguous":** you have two Developer ID certificates. In `release.sh`, replace the name with the 40-character hash from `security find-identity -v`.
- **401 or 403:** the key ID, issuer ID or key role is wrong, or a new Apple agreement is waiting to be accepted.
