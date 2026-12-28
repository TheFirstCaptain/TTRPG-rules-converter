#!/bin/zsh
set -e
exec "${0:A:h}/scripts/build-app.sh" "$@"
