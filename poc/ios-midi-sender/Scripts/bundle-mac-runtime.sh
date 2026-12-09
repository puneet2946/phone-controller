#!/bin/bash
set -euo pipefail

# Locate repo root relative to poc/ios-midi-sender
PROJECT_DIR_PATH="${SRCROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
REPO_ROOT="$(cd "${PROJECT_DIR_PATH}/../.." && pwd)"

if [ -n "${BUILT_PRODUCTS_DIR:-}" ] && [ -n "${CONTENTS_FOLDER_PATH:-}" ]; then
    RUNTIME_DIR="${BUILT_PRODUCTS_DIR}/${CONTENTS_FOLDER_PATH}/Resources/Runtime"
else
    RUNTIME_DIR="${1:?Usage: bundle-mac-runtime.sh <output-runtime-dir>}"
fi

BUILD_SCRATCH="${TARGET_TEMP_DIR:-/tmp/phonecontroller-runtime-build}"
mkdir -p "${RUNTIME_DIR}" "${BUILD_SCRATCH}"

# Build-time tool discovery (bundled runtime itself will NOT depend on Homebrew or PATH)
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

NODE_SRC="$(command -v node || true)"
if [ -z "${NODE_SRC}" ] || [ ! -x "${NODE_SRC}" ]; then
    echo "error: Node.js binary not found at build time to bundle into PhoneControllerMac.app" >&2
    exit 1
fi

ESBUILD_BIN="${REPO_ROOT}/node_modules/.bin/esbuild"
if [ ! -x "${ESBUILD_BIN}" ]; then
    echo "error: esbuild not found at ${ESBUILD_BIN}. Run npm install in ${REPO_ROOT}." >&2
    exit 1
fi

SIGN_ID="${EXPANDED_CODE_SIGN_IDENTITY:--}"
if [ -z "${SIGN_ID}" ]; then
    SIGN_ID="-"
fi

echo "[bundle-mac-runtime] Repo root: ${REPO_ROOT}"
echo "[bundle-mac-runtime] Target runtime dir: ${RUNTIME_DIR}"

# 1. Bundle Node.js server entrypoint (TS + @pc/shared + ws -> single ESM file)
SERVER_OUT="${RUNTIME_DIR}/server/src/index.mjs"
mkdir -p "$(dirname "${SERVER_OUT}")"
"${ESBUILD_BIN}" "${REPO_ROOT}/server/src/index.ts" \
    --bundle \
    --platform=node \
    --format=esm \
    --outfile="${SERVER_OUT}" \
    --banner:js='import { createRequire as __pcCreateRequire } from "node:module"; const require = __pcCreateRequire(import.meta.url);'

# 2. Build & bundle keyboard-bridge binary
KB_SRC="${REPO_ROOT}/server/native/KeyboardBridge.swift"
KB_OUT="${RUNTIME_DIR}/server/native/keyboard-bridge"
mkdir -p "$(dirname "${KB_OUT}")"
if [ ! -x "${KB_OUT}" ] || [ "${KB_SRC}" -nt "${KB_OUT}" ]; then
    echo "[bundle-mac-runtime] Compiling keyboard-bridge..."
    swiftc -O "${KB_SRC}" -o "${KB_OUT}"
    codesign --force --sign "${SIGN_ID}" --timestamp=none "${KB_OUT}"
fi

# 3. Build & bundle Swift MIDI executables (mac-midi-output & mac-midi-receiver)
MIDI_PKG="${REPO_ROOT}/poc/mac-midi-receiver"
MIDI_SCRATCH="${BUILD_SCRATCH}/mac-midi-receiver"
MIDI_RELEASE_OUT="${RUNTIME_DIR}/poc/mac-midi-receiver/.build/release"
mkdir -p "${MIDI_RELEASE_OUT}"

echo "[bundle-mac-runtime] Building mac-midi-output and mac-midi-receiver (release)..."
swift build -c release --package-path "${MIDI_PKG}" --scratch-path "${MIDI_SCRATCH}" --product mac-midi-output
swift build -c release --package-path "${MIDI_PKG}" --scratch-path "${MIDI_SCRATCH}" --product mac-midi-receiver

MIDI_BIN_DIR="$(swift build -c release --package-path "${MIDI_PKG}" --scratch-path "${MIDI_SCRATCH}" --show-bin-path)"
cp -f "${MIDI_BIN_DIR}/mac-midi-output" "${MIDI_RELEASE_OUT}/mac-midi-output"
cp -f "${MIDI_BIN_DIR}/mac-midi-receiver" "${MIDI_RELEASE_OUT}/mac-midi-receiver"
chmod +x "${MIDI_RELEASE_OUT}/mac-midi-output" "${MIDI_RELEASE_OUT}/mac-midi-receiver"
codesign --force --sign "${SIGN_ID}" --timestamp=none "${MIDI_RELEASE_OUT}/mac-midi-output"
codesign --force --sign "${SIGN_ID}" --timestamp=none "${MIDI_RELEASE_OUT}/mac-midi-receiver"

# 4. Bundle self-contained Node.js binary + relinked dylibs (zero Homebrew runtime dependency)
NODE_REAL="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "${NODE_SRC}")"
NODE_STAMP="${RUNTIME_DIR}/.node-stamp"
EXPECTED_STAMP="${NODE_REAL}:$(stat -f '%m:%z' "${NODE_REAL}"):${SIGN_ID}"

if [ ! -x "${RUNTIME_DIR}/bin/node" ] || [ ! -f "${NODE_STAMP}" ] || [ "$(cat "${NODE_STAMP}")" != "${EXPECTED_STAMP}" ]; then
    echo "[bundle-mac-runtime] Bundling self-contained Node runtime from ${NODE_REAL}..."
    rm -rf "${RUNTIME_DIR}/bin" "${RUNTIME_DIR}/lib"
    mkdir -p "${RUNTIME_DIR}/bin" "${RUNTIME_DIR}/lib"

    python3 - "${NODE_REAL}" "${RUNTIME_DIR}" "${SIGN_ID}" <<'PYEOF'
import os, shutil, subprocess, sys

node_real, runtime_dir, sign_id = sys.argv[1], sys.argv[2], sys.argv[3]
bin_dir = os.path.join(runtime_dir, "bin")
lib_dir = os.path.join(runtime_dir, "lib")
node_dest = os.path.join(bin_dir, "node")
shutil.copy2(node_real, node_dest)
os.chmod(node_dest, 0o755)

def otool_deps(path):
    out = subprocess.check_output(["otool", "-L", path], text=True).splitlines()[1:]
    deps = []
    for line in out:
        dep = line.strip().split(" ")[0]
        if dep:
            deps.append(dep)
    return deps

# Map reference string -> (source_real_path, target_filename)
copied_libs = {}  # target_filename -> source_real_path
queue = [(node_dest, os.path.dirname(node_real), True)]

while queue:
    binary_path, orig_dir, is_main_bin = queue.pop(0)
    deps = otool_deps(binary_path)
    for dep in deps:
        if dep.startswith("/usr/lib/") or dep.startswith("/System/Library/"):
            continue
        if dep.startswith("@loader_path/"):
            rel = dep[len("@loader_path/"):]
            candidate = os.path.normpath(os.path.join(orig_dir, rel))
        elif dep.startswith("/opt/homebrew/") or dep.startswith("/usr/local/"):
            candidate = dep
        else:
            continue

        if not os.path.exists(candidate):
            continue

        target_name = os.path.basename(dep)
        dest_lib = os.path.join(lib_dir, target_name)
        real_src = os.path.realpath(candidate)

        if target_name not in copied_libs:
            copied_libs[target_name] = real_src
            shutil.copy2(real_src, dest_lib)
            os.chmod(dest_lib, 0o755)
            queue.append((dest_lib, os.path.dirname(real_src), False))

        new_ref = f"@loader_path/../lib/{target_name}" if is_main_bin else f"@loader_path/{target_name}"
        if dep != new_ref:
            subprocess.check_call(["install_name_tool", "-change", dep, new_ref, binary_path])

# Fix dylib IDs and re-sign
for target_name in sorted(copied_libs):
    dest_lib = os.path.join(lib_dir, target_name)
    subprocess.check_call(["install_name_tool", "-id", f"@loader_path/{target_name}", dest_lib])
    subprocess.check_call(["codesign", "--force", "--sign", sign_id, "--timestamp=none", dest_lib])

subprocess.check_call(["codesign", "--force", "--sign", sign_id, "--timestamp=none", node_dest])
print(f"[bundle-mac-runtime] Relinked and signed node + {len(copied_libs)} dylibs.")
PYEOF

    echo "${EXPECTED_STAMP}" > "${NODE_STAMP}"
fi
