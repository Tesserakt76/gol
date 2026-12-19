#!/bin/sh
# Baut gol im Projektstamm (lang/ und assets/ werden neben der Binärdatei erwartet).
set -e
cd "$(dirname "$0")"
odin build src -out:gol -o:speed "$@"
