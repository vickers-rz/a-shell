#!/bin/sh

set -eu

url="${1:-https://www.youtube.com/watch?v=zKmxAB9OfYM}"
cookie_file="${HOME}/Library/Application Support/GeminiASR/youtube-cookies.txt"

if [ ! -r "${cookie_file}" ]; then
    echo "Cookie file is missing or unreadable: ${cookie_file}" >&2
    exit 2
fi

exec yt-dlp-nightly \
    --verbose \
    --list-formats \
    --cookies "${cookie_file}" \
    --js-runtimes quickjs:qjs \
    --remote-components ejs:github \
    "${url}"
