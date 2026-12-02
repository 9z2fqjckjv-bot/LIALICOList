#!/usr/bin/env bash
set -euo pipefail

RUNTIME="${1:-win-x64}"
SELF_CONTAINED="${SELF_CONTAINED:-false}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_DIR="$(dirname "${SCRIPT_DIR}")"
OUTPUT_DIR="${WORKSPACE_DIR}/KMZViewer-${RUNTIME}"
APP_PROJ="${SCRIPT_DIR}/src/KMZViewer.App/KMZViewer.App.csproj"
TEST_PROJ="${SCRIPT_DIR}/tests/KMZViewer.Core.Tests/KMZViewer.Core.Tests.csproj"

echo "==> Running KMZViewer.Core unit tests..."
dotnet test "${TEST_PROJ}" -c Release

rm -rf "${OUTPUT_DIR}"

if [[ "${SELF_CONTAINED}" == "true" ]]; then
  echo "==> Publishing KMZViewer (${RUNTIME}, Self-Contained Single-File)..."
  dotnet publish "${APP_PROJ}" \
    -c Release \
    -r "${RUNTIME}" \
    --self-contained true \
    -p:PublishSingleFile=true \
    -p:IncludeNativeLibrariesForSelfExtract=true \
    -p:DebugType=None \
    -p:DebugSymbols=false \
    -o "${OUTPUT_DIR}"
else
  echo "==> Publishing KMZViewer (${RUNTIME}, Framework-Dependent)..."
  dotnet publish "${APP_PROJ}" \
    -c Release \
    -r "${RUNTIME}" \
    --self-contained false \
    -p:DebugType=None \
    -p:DebugSymbols=false \
    -o "${OUTPUT_DIR}"
fi

echo "==> Successfully built ${OUTPUT_DIR}/KMZViewer.exe"
