#!/bin/bash

# Convert the Python release payload downloaded by downloadFrameworks.sh into
# the Resources layout expected by this project's full a-Shell target.
#
# Optional environment variables:
#   ASHELL_PYTHON_ROOT          extracted payload root (default: cpython)
#   ASHELL_RESOURCE_ROOT        destination resource root (default: Resources)
#   ASHELL_FRAMEWORK_ID_PREFIX  framework bundle-id prefix
#
# The destination Library and Frameworks directories are replaced only after
# all inputs have been validated and a complete staging tree has been built.

set -euo pipefail

ASHELL_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ASHELL_REPO_ROOT="$(cd "${ASHELL_SCRIPT_DIR}/.." && pwd)"
ASHELL_PYTHON_INPUT="${ASHELL_PYTHON_ROOT:-${ASHELL_REPO_ROOT}/cpython}"
ASHELL_RESOURCE_OUTPUT="${ASHELL_RESOURCE_ROOT:-${ASHELL_REPO_ROOT}/Resources}"
ASHELL_ID_PREFIX="${ASHELL_FRAMEWORK_ID_PREFIX:-local.ashell}"

if [[ ! -f "${ASHELL_REPO_ROOT}/a-Shell.xcodeproj/project.pbxproj" ]]; then
    echo "error: repository root could not be validated" >&2
    exit 1
fi

if [[ ! -d "${ASHELL_PYTHON_INPUT}/Library" ]]; then
    echo "error: missing ${ASHELL_PYTHON_INPUT}/Library" >&2
    echo "run ./downloadFrameworks.sh first" >&2
    exit 1
fi

if [[ ! -d "${ASHELL_PYTHON_INPUT}/XcFrameworks" ]]; then
    echo "error: missing ${ASHELL_PYTHON_INPUT}/XcFrameworks" >&2
    echo "the downloaded Python payload has an unexpected layout" >&2
    exit 1
fi

ASHELL_STAGE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ashell-python-stage.XXXXXX")"
trap 'rm -rf "${ASHELL_STAGE_ROOT}"' EXIT

mkdir -p "${ASHELL_STAGE_ROOT}/Resources/Frameworks"
cp -R "${ASHELL_PYTHON_INPUT}/Library" "${ASHELL_STAGE_ROOT}/Resources/Library"

ASHELL_FRAMEWORK_COUNT=0

for ASHELL_XCFRAMEWORK in \
    "${ASHELL_PYTHON_INPUT}"/XcFrameworks/python3_ios*.xcframework \
    "${ASHELL_PYTHON_INPUT}"/XcFrameworks/pythonA*.xcframework
do
    [[ -d "${ASHELL_XCFRAMEWORK}" ]] || continue

    ASHELL_SOURCE_FRAMEWORK=""
    while IFS= read -r ASHELL_CANDIDATE; do
        ASHELL_SOURCE_FRAMEWORK="${ASHELL_CANDIDATE}"
        break
    done < <(find "${ASHELL_XCFRAMEWORK}/ios-arm64" -maxdepth 1 \
        -type d -name '*.framework' -print 2>/dev/null)

    if [[ -z "${ASHELL_SOURCE_FRAMEWORK}" ]]; then
        echo "warning: no ios-arm64 framework in ${ASHELL_XCFRAMEWORK}" >&2
        continue
    fi

    ASHELL_SOURCE_NAME="$(basename "${ASHELL_SOURCE_FRAMEWORK}" .framework)"
    case "${ASHELL_SOURCE_NAME}" in
        python3_ios)
            ASHELL_DEST_NAME="Python"
            ;;
        python3_ios-*)
            ASHELL_DEST_NAME="Python-${ASHELL_SOURCE_NAME#python3_ios-}"
            ;;
        pythonA)
            ASHELL_DEST_NAME="pythonA"
            ;;
        pythonA-*)
            ASHELL_DEST_NAME="PythonA${ASHELL_SOURCE_NAME#pythonA-}"
            ;;
        *)
            echo "warning: unsupported framework name ${ASHELL_SOURCE_NAME}" >&2
            continue
            ;;
    esac

    ASHELL_DEST_FRAMEWORK="${ASHELL_STAGE_ROOT}/Resources/Frameworks/${ASHELL_DEST_NAME}.framework"
    cp -R "${ASHELL_SOURCE_FRAMEWORK}" "${ASHELL_DEST_FRAMEWORK}"
    rm -rf "${ASHELL_DEST_FRAMEWORK}/_CodeSignature"

    if [[ ! -f "${ASHELL_DEST_FRAMEWORK}/${ASHELL_SOURCE_NAME}" ]]; then
        echo "error: missing binary for ${ASHELL_SOURCE_NAME}" >&2
        exit 1
    fi

    mv \
        "${ASHELL_DEST_FRAMEWORK}/${ASHELL_SOURCE_NAME}" \
        "${ASHELL_DEST_FRAMEWORK}/${ASHELL_DEST_NAME}"

    ASHELL_INFO_PLIST="${ASHELL_DEST_FRAMEWORK}/Info.plist"
    ASHELL_SAFE_ID_NAME="$(printf '%s' "${ASHELL_DEST_NAME}" | tr '_' '-')"
    plutil -replace CFBundleExecutable -string "${ASHELL_DEST_NAME}" "${ASHELL_INFO_PLIST}"
    plutil -replace CFBundleName -string "${ASHELL_DEST_NAME}" "${ASHELL_INFO_PLIST}"
    plutil -replace CFBundleIdentifier \
        -string "${ASHELL_ID_PREFIX}.${ASHELL_SAFE_ID_NAME}" \
        "${ASHELL_INFO_PLIST}"

    ASHELL_DEST_BINARY="${ASHELL_DEST_FRAMEWORK}/${ASHELL_DEST_NAME}"
    install_name_tool \
        -id "@rpath/${ASHELL_DEST_NAME}.framework/${ASHELL_DEST_NAME}" \
        "${ASHELL_DEST_BINARY}"

    if [[ "${ASHELL_SOURCE_NAME}" == python3_ios-* ]] && \
       otool -L "${ASHELL_DEST_BINARY}" | \
           grep -Fq '@rpath/python3_ios.framework/python3_ios'; then
        install_name_tool \
            -change '@rpath/python3_ios.framework/python3_ios' \
            '@rpath/Python.framework/Python' \
            "${ASHELL_DEST_BINARY}"
    fi

    ASHELL_FRAMEWORK_COUNT=$((ASHELL_FRAMEWORK_COUNT + 1))
done

if [[ "${ASHELL_FRAMEWORK_COUNT}" -lt 300 ]]; then
    echo "error: expected at least 300 arm64 Python frameworks, found ${ASHELL_FRAMEWORK_COUNT}" >&2
    exit 1
fi

mkdir -p "${ASHELL_RESOURCE_OUTPUT}"
rm -rf "${ASHELL_RESOURCE_OUTPUT}/Library"
rm -rf "${ASHELL_RESOURCE_OUTPUT}/Frameworks"
mv "${ASHELL_STAGE_ROOT}/Resources/Library" "${ASHELL_RESOURCE_OUTPUT}/Library"
mv "${ASHELL_STAGE_ROOT}/Resources/Frameworks" "${ASHELL_RESOURCE_OUTPUT}/Frameworks"

echo "Prepared ${ASHELL_FRAMEWORK_COUNT} arm64 iOS Python frameworks."
echo "Library: ${ASHELL_RESOURCE_OUTPUT}/Library"
echo "Frameworks: ${ASHELL_RESOURCE_OUTPUT}/Frameworks"
