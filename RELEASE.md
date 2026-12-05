# Packaging MacResourceBar

Run `RELEASE_MODE=local ./script/package_dmg.sh` for a development image in `Release/`. The `-local.dmg` is for local use only.

## Authorized public release

Inspect the live menu bar, popover, search, sorting, filters, saved order after relaunch and both refresh modes. For sampling changes, compare overhead under the same workload. [Build and measurement commands](README.md#build-and-run)

For an authorized submission, export `DEVELOPER_ID_APPLICATION` and run `RELEASE_MODE=public ./script/package_dmg.sh`. The script lists accepted credential groups if one is missing. Publish the verified DMG and matching checksum together.
