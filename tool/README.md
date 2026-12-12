# tool/

`build_app.sh mock|real|realdev|release` builds the macOS app with the local identity
`MenuBarLanes Local Signing` (override with `VW_SIGN_IDENTITY`), never ad-hoc, so the
designated requirement stays `identifier + certificate root` and TCC/Keychain grants
can persist. It prints the designated requirement, retries the known
FlutterSecureStorageDarwinPlugin link flake once, and never launches the app.
`release` only prints the Developer ID + notarization steps.
