#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

TAG="$(sed -nE 's/^[[:space:]]*static let releaseTag = "(v[^"]+)"$/\1/p' Tokei/Sources/Tokei/AppVersion.swift)"
if [[ ! "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Invalid releaseTag in AppVersion.swift." >&2
    exit 1
fi
if [[ -n "$(git status --porcelain)" ]]; then
    echo "Commit or remove working-tree changes before tagging." >&2
    exit 1
fi

git fetch origin refs/heads/main:refs/remotes/origin/main
if [[ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
    echo "HEAD must match origin/main." >&2
    exit 1
fi
REMOTE_TAG="$(git ls-remote --refs origin "refs/tags/$TAG")"
if git show-ref --verify --quiet "refs/tags/$TAG" || [[ -n "$REMOTE_TAG" ]]; then
    echo "Tag $TAG already exists locally or on origin." >&2
    exit 1
fi

git tag -a "$TAG" -m "Meterly $TAG"
git push origin "refs/tags/$TAG"
echo "Find the release run with: gh run list --workflow release.yml --branch $TAG"
echo "Watch it with: gh run watch RUN_ID"
