# Packaging MacResourceBar

Run `RELEASE_MODE=local ./script/package_dmg.sh` for a development image in `Release/`. The `-local.dmg` is for local use only.

## Authorized public release

Inspect the live menu bar, popover, search, sorting, filters, saved order after relaunch and both refresh modes. For sampling changes, compare overhead under the same workload. [Build and measurement commands](README.md#build-and-run)

Set `DEVELOPER_ID_APPLICATION` to the full Keychain identity. Supply one notarization method.

- **Keychain** — create a profile with `xcrun notarytool store-credentials MacResourceBar-notary` and set `NOTARYTOOL_PROFILE=MacResourceBar-notary`.
- **App Store Connect** — set `APP_STORE_CONNECT_KEY_FILE`, `APP_STORE_CONNECT_KEY_ID` and `APP_STORE_CONNECT_ISSUER_ID`.
- **Apple ID** — set `APPLE_ID`, `APPLE_TEAM_ID` and `APPLE_APP_SPECIFIC_PASSWORD`.

Export the selected variables. Run `RELEASE_MODE=public ./script/package_dmg.sh` when authorized to submit to Apple. Publish only the verified public DMG from that run and its matching SHA-256 file.
