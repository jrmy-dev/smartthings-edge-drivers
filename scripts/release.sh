#!/usr/bin/env bash
# Cut a release from the conventional commits since the last version tag:
#
#   scripts/release.sh                    # bump, CHANGELOG.md, commit, tag, push, GitHub release,
#                                         # then package the changed drivers to the public channel
#   scripts/release.sh --dry-run          # print the next version and its notes, change nothing
#   scripts/release.sh --initial 1.0.0    # first release, when there is no version tag yet
#   scripts/release.sh --publish-only     # finish a release whose push or publish failed
#
# A breaking change (`type!:` or a `BREAKING CHANGE:` footer) bumps the major, a `feat` the
# minor, a `fix` or `perf` the patch; anything else alone releases nothing. Maintainers only:
# it needs push rights, `gh`, `node` and the SmartThings CLI signed in to the channel's owner.
set -euo pipefail
tree=""

readonly CHANNEL_ID="a15b1510-b85d-4bc1-a876-e1dbb2052a67"

dry_run=false
publish_only=false
initial=""
while (($#)); do
  case "$1" in
    --dry-run) dry_run=true ;;
    --initial) initial="${2:-}"; shift ;;
    --publish-only) publish_only=true ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

cd "$(git rev-parse --show-toplevel)"
die() { echo "error: $*" >&2; exit 1; }
! { $dry_run && $publish_only; } || die "--dry-run and --publish-only do not go together"

# One changelog section: the feat, fix and perf commits of a range, breaking ones first.
section() {
  local range="$1" version="$2" date="$3" log
  log="$(git log --no-merges --format='%h%x1f%s%x1f%b%x1e' "$range")"
  printf '## %s — %s\n' "$version" "$date"
  awk -v RS='\036' -F'\037' '
    function entry(subject, hash,   scope, text) {
      text = subject
      sub(/^[a-z]+(\([^)]*\))?!?: /, "", text)
      scope = ""
      if (match(subject, /^[a-z]+\([^)]*\)/)) {
        scope = substr(subject, 1, RLENGTH)
        sub(/^[a-z]+\(/, "", scope); sub(/\)$/, "", scope)
        scope = "**" scope ":** "
      }
      return "- " scope text " (" hash ")"
    }
    {
      sub(/^\n+/, "")
      hash = $1; subject = $2; body = $3
      if (subject !~ /^[a-z]+(\([^)]*\))?!?: /) next
      type = subject; sub(/[(!:].*/, "", type)
      breaking = subject ~ /^[a-z]+(\([^)]*\))?!: / || body ~ /(^|\n)BREAKING[ -]CHANGE: /
      line = entry(subject, hash)
      if (breaking) brk = brk line "\n"
      else if (type == "feat") feat = feat line "\n"
      else if (type == "fix") fix = fix line "\n"
      else if (type == "perf") perf = perf line "\n"
    }
    END {
      if (brk != "") printf "\n### Breaking changes\n\n%s", brk
      if (feat != "") printf "\n### Features\n\n%s", feat
      if (fix != "") printf "\n### Fixes\n\n%s", fix
      if (perf != "") printf "\n### Performance\n\n%s", perf
      if (brk feat fix perf == "") printf "\nNo user-facing change.\n"
    }' <<<"$log"
  printf '\n'
}

# The range a tag covers: from the previous version tag, or the whole history for the first.
tag_range() {
  local prev
  prev="$(git describe --tags --abbrev=0 --match 'v[0-9]*' "$1^" 2>/dev/null || true)"
  if [[ -n "$prev" ]]; then echo "$prev..$1"; else echo "$1"; fi
}

preflight() {
  local tool
  for tool in gh node smartthings; do command -v "$tool" >/dev/null || die "$tool is required"; done
  gh auth status >/dev/null 2>&1 || die "gh is not signed in: gh auth login"
  smartthings edge:channels "$CHANNEL_ID" >/dev/null || die "the SmartThings CLI cannot read the channel"
}

# Push the tag, package each driver that changed in the tag's range, from the tag's own files,
# and assign it to the channel, then create the GitHub release: a missing release means an
# unfinished publish. A rerun packages every changed driver again, as a new version.
publish() {
  local tag="$1" range notes driver out driver_id version drivers=()
  range="$(tag_range "$tag")"
  notes="$(section "$range" "${tag#v}" "$(git log -1 --format=%cs "$tag")" | tail -n +2)"
  if [[ "$range" == *..* ]]; then
    mapfile -t drivers < <(git diff --name-only "${range%..*}" "$tag" -- drivers | cut -d/ -f2 | sort -u)
  else
    mapfile -t drivers < <(git ls-tree --name-only "$tag" drivers/ | cut -d/ -f2)
  fi
  git push -q --atomic origin main "$tag" ||
    die "the push failed: merge origin/main into main (never rebase: $tag must stay on main), then run --publish-only"
  tree="$(mktemp -d)"
  trap '[[ -z "$tree" ]] || rm -rf "$tree"' EXIT
  git archive "$tag" drivers | tar -x -C "$tree"
  for driver in "${drivers[@]}"; do
    [[ -f "$tree/drivers/$driver/config.yml" ]] || continue
    out="$(smartthings edge:drivers:package "$tree/drivers/$driver" --json)" || die "packaging $driver failed"
    driver_id="$(node -e 'console.log(JSON.parse(process.argv[1]).driverId ?? "")' "$out")" ||
      die "unreadable package output for $driver"
    version="$(node -e 'console.log(JSON.parse(process.argv[1]).version ?? "")' "$out")"
    [[ -n "$driver_id" && -n "$version" ]] || die "no driver id or version in the package output of $driver"
    smartthings edge:channels:assign "$driver_id" "$version" --channel "$CHANNEL_ID" >/dev/null ||
      die "assigning $driver to the channel failed"
    echo "published $driver $version"
  done
  gh release view "$tag" >/dev/null 2>&1 || gh release create "$tag" --title "$tag" --notes "$notes"
}

if $publish_only; then
  [[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || die "run it on main"
  tag="$(git tag -l 'v[0-9]*' --sort=-v:refname | head -n 1)"
  [[ -n "$tag" ]] || die "no release tag"
  git merge-base --is-ancestor "$tag" HEAD || die "$tag is not on main: it was rebased away"
  preflight
  if gh release view "$tag" >/dev/null 2>&1 && [[ -n "$(git ls-remote --tags origin "refs/tags/$tag")" ]]; then
    echo "$tag is already published"
    exit 0
  fi
  publish "$tag"
  exit 0
fi

if last="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null)"; then
  [[ -z "$initial" ]] || die "--initial is only for the first release (last tag: $last)"
  [[ "$last" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || die "last tag '$last' is not vX.Y.Z"
  major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
  range="$last..HEAD"
else
  [[ "$initial" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no version tag yet: pass --initial X.Y.Z"
  last=""
  range="HEAD"
fi

log="$(git log --no-merges --format='%s%x1f%b%x1e' "$range")"
level="$(awk -v RS='\036' -F'\037' '
  { sub(/^\n+/, "") }
  $1 !~ /^[a-z]+(\([^)]*\))?!?: / { next }
  $1 ~ /^[a-z]+(\([^)]*\))?!: / || $2 ~ /(^|\n)BREAKING[ -]CHANGE: / { l = 3; next }
  $1 ~ /^feat(\([^)]*\))?: / { if (l < 2) l = 2; next }
  $1 ~ /^(fix|perf)(\([^)]*\))?: / { if (l < 1) l = 1 }
  END { print l + 0 }' <<<"$log")"
if [[ -n "$initial" ]]; then
  next="$initial"
else
  case "$level" in
    3) next="$((major + 1)).0.0" ;;
    2) next="$major.$((minor + 1)).0" ;;
    1) next="$major.$minor.$((patch + 1))" ;;
    *)
      if command -v gh >/dev/null && gh auth status >/dev/null 2>&1 && git fetch -q origin main; then
        if ! git merge-base --is-ancestor "$last" origin/main || ! gh release view "$last" >/dev/null 2>&1; then
          die "$last is not fully published: run --publish-only"
        fi
      else
        echo "warning: could not check that $last is published (gh or the network)" >&2
      fi
      echo "nothing to release since $last (no feat, fix, perf or breaking change)"
      exit 0
      ;;
  esac
fi

# The whole changelog, rebuilt from the tags each time, newest first: no hand-kept state.
changelog() {
  local tags tag i sections=()
  mapfile -t tags < <(git tag -l 'v[0-9]*' --sort=v:refname)
  for tag in "${tags[@]}"; do
    sections+=("$(section "$(tag_range "$tag")" "${tag#v}" "$(git log -1 --format=%cs "$tag")")")
  done
  sections+=("$(section "$range" "$next" "$(date +%F)")")
  printf '# Changelog\n\nGenerated by `scripts/release.sh` from the conventional commits: do not edit by hand.\n\n'
  for ((i = ${#sections[@]} - 1; i >= 0; i--)); do
    printf '%s\n\n' "${sections[i]}"
  done
}

if $dry_run; then
  echo "next version: $next (last: ${last:-none})"
  section "$range" "$next" "$(date +%F)" | tail -n +2
  exit 0
fi

[[ -z "$(git status --porcelain --untracked-files=no)" ]] || die "the work tree has changes: commit or stash them"
[[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || die "release from main"
git rev-parse -q --verify "refs/tags/v$next" >/dev/null && die "tag v$next already exists"
[[ -z "$(git ls-remote --tags origin "refs/tags/v$next")" ]] || die "tag v$next already exists on origin"
preflight
git fetch -q origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] ||
  die "main is not in sync with origin/main: pull or push first"
[[ -z "$last" ]] || gh release view "$last" >/dev/null 2>&1 ||
  die "$last is not fully published: run --publish-only first"

changelog >CHANGELOG.md
git add CHANGELOG.md
git commit -q -m "chore: release v$next"
git tag "v$next"
publish "v$next"
echo "released v$next"
