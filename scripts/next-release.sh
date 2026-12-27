#!/bin/bash
# Emit only safe, validated step outputs. No version commit is pushed to main.
set -euo pipefail
previous=${1:?Pass the latest published tag}
if [[ ! "$previous" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "Expected a stable vMAJOR.MINOR.PATCH release" >&2
  exit 1
fi
version="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.$((10#${BASH_REMATCH[3]} + 1))"
ref="refs/tags/$previous"
git rev-parse --verify "$ref^{commit}" >/dev/null
if git merge-base --is-ancestor HEAD "$ref"; then
  echo "This commit was already released in $previous or earlier. Skipping." >&2
  exit 0
fi
if ! git merge-base --is-ancestor "$ref" HEAD; then
  echo "The latest release is not an ancestor of this commit." >&2
  exit 1
fi
if git show-ref --verify --quiet "refs/tags/v$version"; then
  echo "Tag v$version already exists. Refusing to overwrite it." >&2
  exit 1
fi

# v0.1.5 was build 6. GitHub preserves the run number on retries.
[[ "${GITHUB_RUN_NUMBER:?}" =~ ^[1-9][0-9]{0,17}$ ]] ||
  { echo "Invalid GitHub run number." >&2; exit 1; }
printf 'version=%s\nbuild=%s\nprevious=%s\n' "$version" "$((6 + GITHUB_RUN_NUMBER))" "$previous"
