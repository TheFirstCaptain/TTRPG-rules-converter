#!/bin/zsh
set -e
cd "${0:A:h:h}"
./scripts/build-app.sh
open ".build/Rulebook Converter.app"
