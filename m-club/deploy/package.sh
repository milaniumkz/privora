#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 || ! -f "$1/index.html" ]]; then
  echo "Usage: package.sh WEB_BUILD_DIRECTORY OUTPUT.tar.gz" >&2
  exit 1
fi

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
stage="$(mktemp -d)"
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/mclub/server" "$stage/mclub/deploy" "$stage/mclub/web"
cp -R -- "$project/server/"{src,sql,console,package.json,package-lock.json,README.md} "$stage/mclub/server/"
cp -- "$project/deploy/"{Dockerfile,compose.yaml,.env.example,README.md} "$stage/mclub/deploy/"
cp -R -- "$1/." "$stage/mclub/web/"
cp -- "$project/deploy/launch.dockerignore" "$stage/mclub/.dockerignore"
tar -czf "$2" -C "$stage" mclub
