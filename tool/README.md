# tool/

`build_app.sh mock|real|realdev|release` builds the macOS app with the local identity
`MenuBarLanes Local Signing` (override with `VW_SIGN_IDENTITY`), never ad-hoc, so the
designated requirement stays `identifier + certificate root` and TCC/Keychain grants
can persist. It prints the designated requirement, retries the known
FlutterSecureStorageDarwinPlugin link flake once, and never launches the app.
`release` only prints the Developer ID + notarization steps.

Modes: `mock` is a debug build on a throwaway data folder with mock data and the developer harness; `real` is a debug build on the real data folder; `realdev` is `real` plus the developer harness (file-driven commands in `/tmp`, launch-time audit and re-transcribe hooks), for testing on real data; `release` prints the signing steps.

`build_shim.sh` recompiles the MCP stdio shim (`tool/vw_mcp_shim.dart`) into `assets/helpers/vw-mcp-shim`. Run it whenever the tool definitions in `lib/features/mcp/mcp_tool_defs.dart` change, then rebuild the app so the new shim is bundled.
