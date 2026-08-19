#!/bin/sh
# Produce a read-only, credential-free inventory of an a-Shell environment.

set +e

section() {
    printf '\n## %s\n' "$1"
}

run() {
    printf '\n$ %s\n' "$*"
    "$@" 2>&1
    printf '[exit=%s]\n' "$?"
}

section identity
run date
run uname -a
run pwd
printf 'HOME=%s\n' "$HOME"
printf 'PATH=%s\n' "$PATH"

section python
run command -v python3
run python3 -VV
run python3 -c 'import sys,sysconfig,platform; print("executable=",sys.executable); print("prefix=",sys.prefix); print("platform=",platform.platform()); print("site=",sysconfig.get_paths())'
run python3 -c 'import ssl; print(ssl.OPENSSL_VERSION); print(ssl.get_default_verify_paths())'
run python3 -c 'import hashlib; print(sorted(hashlib.algorithms_available))'
run python3 -m pip --version
run python3 -m pip list --format=freeze

section python_modules
for module_spec in \
    'google.genai:google-genai' \
    'google.generativeai:google-generativeai' \
    'openai:openai' \
    'yt_dlp:yt-dlp' \
    'requests:requests' \
    'certifi:certifi' \
    'cryptography:cryptography'
do
    module=${module_spec%%:*}
    distribution=${module_spec#*:}
    printf '\n### %s (%s)\n' "$module" "$distribution"
    python3 -c "import importlib,importlib.metadata as m; x=importlib.import_module('$module'); print('file=',getattr(x,'__file__',None)); print('version=',m.version('$distribution'))" 2>&1
    printf '[exit=%s]\n' "$?"
done

section commands
for command_name in yt-dlp ffmpeg ffprobe rg busybox cmake clang git curl wget ssh scp rsync make; do
    printf '\n### %s\n' "$command_name"
    command_path=$(command -v "$command_name" 2>/dev/null)
    if [ -z "$command_path" ]; then
        printf 'not found\n[exit=127]\n'
        continue
    fi
    printf '%s\n' "$command_path"
    case "$command_name" in
        ffmpeg|ffprobe) "$command_name" -version 2>&1 | sed -n '1,3p' ;;
        rg) "$command_name" --version 2>&1 | sed -n '1,2p' ;;
        busybox) "$command_name" 2>&1 | sed -n '1,3p' ;;
        clang|cmake|git|curl|wget|ssh|scp|rsync|make|yt-dlp) "$command_name" --version 2>&1 | sed -n '1,3p' ;;
    esac
    printf '[exit=%s]\n' "$?"
done

section filesystem
run ls -ld "$HOME" "$HOME/Documents" "$HOME/Library" "$HOME/Library/bin" "$HOME/Library/lib" "$HOME/.local/bin"

section complete
printf 'audit_completed=1\n'
