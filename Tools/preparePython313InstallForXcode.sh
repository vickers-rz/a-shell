#!/bin/bash

# Prepare the CPython 3.13 source-build output for the full a-Shell target.
# The operation is staged and Resources/Library + Resources/Frameworks are
# replaced only after the complete runtime has been validated.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PYTHON_ROOT="${ASHELL_PYTHON_ROOT:-${REPO_ROOT}/cpython}"
RESOURCE_ROOT="${ASHELL_RESOURCE_ROOT:-${REPO_ROOT}/Resources}"
ID_PREFIX="${ASHELL_FRAMEWORK_ID_PREFIX:-local.ashell}"
PYTHON_LIBRARY="${PYTHON_ROOT}/Library"
IOS_FRAMEWORKS="${PYTHON_ROOT}/iOS/Frameworks"
BASE_FRAMEWORK="${IOS_FRAMEWORKS}/arm64-iphoneos/Python.framework"

if [[ ! -d "${PYTHON_LIBRARY}/lib/python3.13" ]]; then
    echo "error: missing CPython 3.13 Library output" >&2
    exit 1
fi
if [[ ! -f "${BASE_FRAMEWORK}/Python" ]]; then
    echo "error: missing arm64 Python.framework" >&2
    exit 1
fi

STAGE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ashell-python313-stage.XXXXXX")"
trap 'rm -rf "${STAGE_ROOT}"' EXIT
STAGE_RESOURCES="${STAGE_ROOT}/Resources"
mkdir -p "${STAGE_RESOURCES}/Frameworks"
cp -R "${PYTHON_LIBRARY}" "${STAGE_RESOURCES}/Library"

# iOS extension placeholders are generated next to the installed iOS stdlib.
IOS_DYNLOAD="${IOS_FRAMEWORKS}/arm64-iphoneos/lib/python3.13/lib-dynload"
mkdir -p "${STAGE_RESOURCES}/Library/lib/python3.13/lib-dynload"
if compgen -G "${IOS_DYNLOAD}/*.fwork" >/dev/null; then
    cp "${IOS_DYNLOAD}"/*.fwork \
        "${STAGE_RESOURCES}/Library/lib/python3.13/lib-dynload/"
fi

# Host executables and extension binaries cannot run inside the iOS process.
find "${STAGE_RESOURCES}/Library" -type d -name __pycache__ -prune -exec rm -rf {} +
find "${STAGE_RESOURCES}/Library" -type f \( \
    -name '*.a' -o -name '*.dylib' -o -name '*.so' -o \
    -name '*.exe' -o -name '*.dll' -o -name 'python3.13-config' \
    \) -delete
find "${STAGE_RESOURCES}/Library" -type l -delete

BIN_DIR="${STAGE_RESOURCES}/Library/bin"
mkdir -p "${BIN_DIR}"
rm -f "${BIN_DIR}/python3" "${BIN_DIR}/python3.13"
touch "${BIN_DIR}/python3" "${BIN_DIR}/python3.13"

# Preserve project-provided commands that live beside generated Python tools.
for custom_command in gemini-asr; do
    source_command="${RESOURCE_ROOT}/Library/bin/${custom_command}"
    if [[ -f "${source_command}" ]]; then
        cp "${source_command}" "${BIN_DIR}/${custom_command}"
        chmod +x "${BIN_DIR}/${custom_command}"
    fi
done

# Console scripts created on the Mac contain an absolute build-machine shebang.
for script in "${BIN_DIR}"/*; do
    [[ -f "${script}" && -s "${script}" ]] || continue
    first_line="$(head -n 1 "${script}" || true)"
    if [[ "${first_line}" == '#!'*python* ]]; then
        sed -i '' '1s|^#!.*python[^ ]*|#!/usr/bin/env python3|' "${script}"
    fi
done

# Upstream pip installs pip3/pip3.13 as regular scripts and pip as a symlink.
# Symlinks are removed above because they are not preserved reliably in the
# a-Shell resource copy, so recreate the unversioned command as a real file.
if [[ -f "${BIN_DIR}/pip3" ]]; then
    cp "${BIN_DIR}/pip3" "${BIN_DIR}/pip"
    chmod +x "${BIN_DIR}/pip"
fi

copy_and_patch_framework() {
    local source_framework="$1"
    local destination_name="$2"
    local source_name destination_framework destination_binary plist safe_name

    source_name="$(basename "${source_framework}" .framework)"
    destination_framework="${STAGE_RESOURCES}/Frameworks/${destination_name}.framework"
    cp -R "${source_framework}" "${destination_framework}"
    rm -rf "${destination_framework}/_CodeSignature"

    if [[ "${source_name}" != "${destination_name}" ]]; then
        mv "${destination_framework}/${source_name}" \
            "${destination_framework}/${destination_name}"
        if [[ -f "${destination_framework}/${source_name}.origin" ]]; then
            mv "${destination_framework}/${source_name}.origin" \
                "${destination_framework}/${destination_name}.origin"
        fi
    fi

    destination_binary="${destination_framework}/${destination_name}"
    plist="${destination_framework}/Info.plist"
    [[ -f "${destination_binary}" && -f "${plist}" ]]

    safe_name="$(printf '%s' "${destination_name}" | tr '_' '-')"
    plutil -replace CFBundleExecutable -string "${destination_name}" "${plist}"
    plutil -replace CFBundleName -string "${destination_name}" "${plist}"
    plutil -replace CFBundleIdentifier -string "${ID_PREFIX}.${safe_name}" "${plist}"
    install_name_tool -id \
        "@rpath/${destination_name}.framework/${destination_name}" \
        "${destination_binary}"
}

copy_and_patch_framework "${BASE_FRAMEWORK}" Python

for source_framework in "${IOS_FRAMEWORKS}"/Python-*.framework; do
    [[ -d "${source_framework}" ]] || continue
    copy_and_patch_framework \
        "${source_framework}" "$(basename "${source_framework}" .framework)"
done

# a-Shell keeps a second interpreter namespace for nested pip/setup.py calls.
copy_and_patch_framework "${BASE_FRAMEWORK}" pythonA
for source_framework in "${IOS_FRAMEWORKS}"/Python-*.framework; do
    [[ -d "${source_framework}" ]] || continue
    source_name="$(basename "${source_framework}" .framework)"
    destination_name="PythonA${source_name#Python-}"
    copy_and_patch_framework "${source_framework}" "${destination_name}"
    destination_binary="${STAGE_RESOURCES}/Frameworks/${destination_name}.framework/${destination_name}"
    if otool -L "${destination_binary}" | grep -Fq '@rpath/Python.framework/Python'; then
        install_name_tool -change \
            '@rpath/Python.framework/Python' \
            '@rpath/pythonA.framework/pythonA' \
            "${destination_binary}"
    fi
done

if [[ ! -f "${STAGE_RESOURCES}/Library/lib/python3.13/os.py" ]]; then
    echo "error: staged Python 3.13 standard library is incomplete" >&2
    exit 1
fi
if [[ ! -d "${STAGE_RESOURCES}/Library/lib/python3.13/site-packages/pip" ]]; then
    echo "error: staged pip is missing" >&2
    exit 1
fi
if [[ ! -f "${STAGE_RESOURCES}/Frameworks/Python.framework/Python" || \
      ! -f "${STAGE_RESOURCES}/Frameworks/pythonA.framework/pythonA" ]]; then
    echo "error: staged interpreter frameworks are incomplete" >&2
    exit 1
fi

mkdir -p "${RESOURCE_ROOT}"
rm -rf "${RESOURCE_ROOT}/Library" "${RESOURCE_ROOT}/Frameworks"
mv "${STAGE_RESOURCES}/Library" "${RESOURCE_ROOT}/Library"
mv "${STAGE_RESOURCES}/Frameworks" "${RESOURCE_ROOT}/Frameworks"

echo "Prepared CPython 3.13.1+ runtime."
echo "Library: ${RESOURCE_ROOT}/Library"
echo "Frameworks: ${RESOURCE_ROOT}/Frameworks"
