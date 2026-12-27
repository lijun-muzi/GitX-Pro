#!/bin/bash
# GitHub Actions release gates. Only "publish" can mutate the repository.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=${GITHUB_REPOSITORY:?}
sha=${GITHUB_SHA:?}
fail() { echo "::error::$*" >&2; exit 1; }

[[ "${GITHUB_REF:?}" == refs/heads/main && "$(git rev-parse HEAD)" == "$sha" ]] ||
  fail "Expected the exact main commit selected by GitHub Actions."

# A skipped run must still point at an update the client can download.
validate_release() {
  jq -e --arg tag "$1" --arg sha "$2" --arg url "https://github.com/$repo/releases" \
    --arg name "GitX-Pro-$1-arm64.zip" --arg digest "${3:-}" --arg size "${4:-}" '
    (.id | type == "number") and .tag_name == $tag and .target_commitish == $sha and
    .draft == false and .prerelease == false and .html_url == ($url + "/tag/" + $tag) and
    (.assets | length) == 1 and (.assets[0] |
      .state == "uploaded" and .name == $name and (.size | type == "number") and .size > 0 and
      (.digest | test("^sha256:[0-9a-f]{64}$")) and
      ($digest == "" or .digest == $digest) and ($size == "" or (.size | tostring) == $size) and
      .browser_download_url == ($url + "/download/" + $tag + "/" + $name))' >/dev/null
}

verify_existing_zip() {
  local zip
  zip=$(mktemp "$RUNNER_TEMP/released.XXXXXXXX")
  gh release download "$previous" --repo "$repo" --pattern "GitX-Pro-$previous-arm64.zip" --output - > "$zip"
  [[ "$(wc -c < "$zip" | tr -d ' ')" == "$(jq -r '.assets[0].size' <<< "$latest")" &&
     "sha256:$(shasum -a 256 "$zip" | awk '{print $1}')" == "$(jq -r '.assets[0].digest' <<< "$latest")" ]] ||
    fail "Published ZIP size or SHA-256 mismatch."
  # On Linux, only read the two known members. Never extract or run the app.
  python3 - "$zip" "${previous#v}" <<'PY'
import plistlib, sys, zipfile

root = "GitX-Pro.app/Contents/"
with zipfile.ZipFile(sys.argv[1]) as archive:
    paths = (root + "Info.plist", root + "MacOS/GitX-Pro")
    if any(archive.namelist().count(path) != 1 for path in paths):
        sys.exit("Missing or duplicate app files")
    if archive.getinfo(paths[0]).file_size > 1024 * 1024:
        sys.exit("Unexpected plist size")
    plist = plistlib.loads(archive.read(paths[0]))
    if (plist.get("CFBundleIdentifier") != "com.github.lijun-muzi.GitX-Pro"
            or plist.get("CFBundleShortVersionString") != sys.argv[2]
            or plist.get("CFBundleExecutable") != "GitX-Pro"
            or archive.getinfo(paths[1]).file_size == 0):
        sys.exit("Unexpected app bundle or version")
PY
  rm -f "$zip"
}

# Re-read GitHub, not just the checkout. A manual release may have landed
# while the job waited for a runner or while the compiler was running.
check_candidate() {
  local latest local_ref
  # A later fast-forward of main is fine. A force-pushed-away run must stop.
  gh api "repos/$repo/compare/$sha...main?per_page=1" |
    jq -e --arg sha "$sha" '(.status == "ahead" or .status == "identical") and
      .base_commit.sha == $sha and .merge_base_commit.sha == $sha' >/dev/null ||
    fail "Cannot confirm that this commit is still reachable from main."

  latest=$(gh api "repos/$repo/releases/latest")
  previous=$(jq -er 'select(.draft == false and .prerelease == false) | .tag_name' <<< "$latest")
  [[ "$previous" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid Latest tag."
  local_ref=$(git rev-parse --verify "refs/tags/$previous")
  validate_release "$previous" "$(git rev-parse --verify "refs/tags/$previous^{commit}")" <<< "$latest" ||
    fail "Latest release does not match the tag or lacks a valid arm64 asset."
  gh api "repos/$repo/git/ref/tags/$previous" |
    jq -e --arg oid "$local_ref" '.object.sha == $oid' >/dev/null ||
    fail "Latest tag no longer matches the checkout."

  plan=$(./scripts/next-release.sh "$previous")
  version=$(sed -n 's/^version=//p' <<< "$plan")
  build=$(sed -n 's/^build=//p' <<< "$plan")
  tag=${version:+v$version}
  # Check all pages, including drafts visible to the token. The Mac repeats
  # this with write access before building and again just before publishing.
  gh api --paginate "repos/$repo/releases?per_page=100" |
    jq -es --arg tag "$tag" --arg sha "$sha" --argjson id "$(jq -er .id <<< "$latest")" '
      length > 0 and all(.[]; type == "array") and
      any(.[][]; .id == $id) and all(.[][];
        .draft == false and .tag_name != $tag and ($tag == "" or .target_commitish != $sha))' >/dev/null ||
    fail "Conflicting release, pending draft or incomplete release listing."
  if [[ "$mode" == plan && -z "$plan" ]]; then
    verify_existing_zip
    echo "Already released through $previous. Verified ZIP metadata and digest, skipped macOS." >> "$GITHUB_STEP_SUMMARY"
    exit 0
  fi
  [[ -n "$plan" ]] || fail "This commit was published after preflight. Stopping."
  if [[ "$mode" != plan ]]; then
    [[ "$previous" == "${PREVIOUS:?}" && "$version" == "${RELEASE_VERSION:?}" &&
       "$build" == "${RELEASE_BUILD:?}" && "${RELEASE_ARCH:?}" == arm64 ]] ||
      fail "Release inputs have changed since preflight."
  fi

  gh api "repos/$repo/git/matching-refs/tags/$tag" |
    jq -e --arg ref "refs/tags/$tag" 'type == "array" and all(.[]; .ref != $ref)' >/dev/null ||
    fail "Cannot confirm that tag $tag is free."
}

verify_latest() {
  gh api "repos/$repo/git/ref/tags/$tag" |
    jq -e --arg sha "$sha" '.object.type == "commit" and .object.sha == $sha' >/dev/null &&
  gh api "repos/$repo/releases/latest" | validate_release "$tag" "$sha" "$PACKAGE_DIGEST" "$size"
}

mode=${1:?Expected plan, check or publish}
case "$mode" in
  plan)
    check_candidate
    printf '%s\nready_at=%s\n' "$plan" "$(date +%s)" >> "$GITHUB_OUTPUT"
    echo "Planned $tag ($build) from $previous for $sha." >> "$GITHUB_STEP_SUMMARY"
    ;;
  check) check_candidate ;;
  publish)
    name="GitX-Pro-v${RELEASE_VERSION:?}-arm64.zip"
    [[ -f "${ARCHIVE:?}" && -s "$ARCHIVE" && "$(basename "$ARCHIVE")" == "$name" ]] ||
      fail "Unexpected Apple Silicon archive."
    digest="sha256:$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
    [[ "$digest" == "${PACKAGE_DIGEST:?}" ]] || fail "Archive changed after verification."
    size=$(wc -c < "$ARCHIVE" | tr -d ' ')
    check_candidate
    git log --format='- %s (%h)' "$previous..$sha" > "$RUNNER_TEMP/notes.md"
    gh release create "$tag" "$ARCHIVE" --repo "$repo" --target "$sha" --latest \
      --title "GitX-Pro $tag" --notes-file "$RUNNER_TEMP/notes.md"

    # Only reads may be retried. A failed check never triggers a second upload.
    for delay in 0 2 5; do
      sleep "$delay"
      if verify_latest; then
        echo "Verified $tag for $sha, $name ($size bytes), $digest." >> "$GITHUB_STEP_SUMMARY"
        exit 0
      fi
    done
    fail "Publication attempted. Inspect the tag, Latest and digest before any recovery."
    ;;
  *) fail "Expected plan, check or publish." ;;
esac
