#!/bin/zsh
set -e
cd "${0:A:h}"
./build-app.sh
open ".build/Rulebook Converter.app"
