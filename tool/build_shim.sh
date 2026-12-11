#!/bin/zsh
# Rebuilds the bundled MCP shim (assets/helpers/vw-mcp-shim) from tool/vw_mcp_shim.dart.
set -e
cd "$(dirname "$0")/.."
dart compile exe tool/vw_mcp_shim.dart -o assets/helpers/vw-mcp-shim
ls -la assets/helpers/vw-mcp-shim
