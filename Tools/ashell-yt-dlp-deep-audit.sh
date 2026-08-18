#!/bin/sh
# Read-only yt-dlp / YouTube challenge audit for the App Store build of a-Shell.

set +e

OUTPUT="${HOME}/Documents/ashell-yt-dlp-deep-audit.txt"
TARGET_URL="https://www.youtube.com/watch?v=zKmxAB9OfYM"

exec >"$OUTPUT" 2>&1

section() {
    printf '\n## %s\n' "$1"
}

run() {
    printf '\n$ %s\n' "$*"
    "$@"
    printf '[exit=%s]\n' "$?"
}

section identity
printf 'audit_revision=2-no-heredoc\n'
run date
run uname -a
run pwd
printf 'HOME=%s\n' "$HOME"
printf 'PATH=%s\n' "$PATH"

section commands
for name in yt-dlp python3 jsc deno node qjs quickjs bun ffmpeg curl; do
    printf '\n### %s\n' "$name"
    command -v "$name" 2>&1
done
run yt-dlp --version
run jsc --help

section python_packages
run python3 -VV
run python3 -m pip show yt-dlp
run python3 -m pip show yt-dlp-ejs
run python3 -c 'import importlib.util as u; s=u.find_spec("yt_dlp"); print(None if s is None else (s.origin, list(s.submodule_search_locations or ())))'
run python3 -c 'import importlib.util as u; s=u.find_spec("yt_dlp_ejs"); print(None if s is None else (s.origin, list(s.submodule_search_locations or ())))'
run python3 -c 'import yt_dlp; print(yt_dlp.__file__)'
run python3 -c 'import yt_dlp; from yt_dlp.globals import supported_js_runtimes as r; print(sorted(r.value))'
run python3 -c 'import yt_dlp; from yt_dlp.globals import supported_remote_components as r; print(list(r.value))'

section config_presence
for path in \
    "$HOME/.config/yt-dlp/config" \
    "$HOME/.config/yt-dlp.conf" \
    "$HOME/yt-dlp.conf" \
    "$HOME/Documents/yt-dlp.conf" \
    "$HOME/Library/Application Support/yt-dlp/config"
do
    if [ -f "$path" ]; then
        run ls -l "$path"
    fi
done

section runtime_help
run yt-dlp --help

section exact_url_simulation
run yt-dlp --verbose --no-playlist --simulate \
    -f 'bestaudio[ext=webm]/bestaudio' \
    --print '%(id)s|%(title)s|%(duration)s|%(format_id)s|%(ext)s|%(acodec)s' \
    "$TARGET_URL"

section exact_url_with_remote_ejs
run yt-dlp --verbose --remote-components ejs:github --no-playlist --simulate \
    -f 'bestaudio[ext=webm]/bestaudio' \
    --print '%(id)s|%(title)s|%(duration)s|%(format_id)s|%(ext)s|%(acodec)s' \
    "$TARGET_URL"

section complete
printf 'audit_completed=1\n'
printf 'result_file=%s\n' "$OUTPUT"
