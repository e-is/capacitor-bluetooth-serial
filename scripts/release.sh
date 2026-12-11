#!/bin/bash
# Release the plugin: build, publish to npm, git flow (master + develop + tag), and GitHub release.
#
# One branch per Capacitor major version (= the plugin major version):
#  - the most recent major is released from 'develop' (then merged into 'master')
#  - older majors are released from their maintenance branch 'v<major>.x' (e.g. 'v6.x'), when it exists
# Fixes go into the oldest maintenance branch, then are merged forward (v6.x -> v7.x -> develop).
#
# npm dist-tags: a stable version is tagged 'cap<major>' (e.g. 'cap6'), and also 'latest' if it is the
# highest published version. A pre-release is only tagged 'alpha', 'beta' or 'rc'.
#
# Usage: scripts/release.sh <version> [<release_description>] [options]
#  - version             : x.y.z (or x.y.z-alphaN / -betaN / -rcN)
#  - release_description : a comment on the release (default: 'Release <version>')
# Options:
#  -y, --yes   : skip the confirmation prompt
#  --dry-run   : build and run 'npm publish --dry-run' only (no git change, no GitHub release)
#
# Environment (can be set in '.local/env.sh'):
#  - NPM_TOKEN    : npm auth token (optional: if not logged in, 'npm login' is run interactively)
#  - GITHUB_TOKEN : GitHub token, to create the GitHub release (skipped if not set; requires 'jq' and 'curl')
#
# Requirements: Node.js version of 'engines.node' in package.json (e.g. '>=22.0.0'), if set.
#
# On failure before the npm publish, the files changed by the release are restored (the release can be run again).
# On failure after the npm publish, the remaining steps are printed (to be done manually).

# Get to the root project
if [[ "_" == "_${PROJECT_DIR}" ]]; then
  SCRIPT_DIR=$(dirname "$0")
  PROJECT_DIR=$(cd "${SCRIPT_DIR}/.." && pwd)
  export PROJECT_DIR
fi
cd "${PROJECT_DIR}" || exit 1

# Load local environment, if any
if [[ -f "${PROJECT_DIR}/.local/env.sh" ]]; then
  echo "Loading environment variables from: '.local/env.sh'"
  source "${PROJECT_DIR}/.local/env.sh" || exit 1
fi

# Check the Node.js version, against 'engines.node' in package.json (only the '>=x.y.z' form is supported)
node_version=$(node -v 2>/dev/null | sed 's/^v//')
if [[ -z "$node_version" ]]; then
  echo ">> Unable to detect the Node.js version. Is 'node' in your PATH?"
  exit 1
fi
node_engine=$(node -p "(require('./package.json').engines || {}).node || ''") || exit 1
node_engine_regex='^>=[[:space:]]*([0-9]+(\.[0-9]+)*)$'
if [[ $node_engine =~ $node_engine_regex ]]; then
  node_required="${BASH_REMATCH[1]}"
  if [[ "$(printf '%s\n%s\n' "$node_required" "$node_version" | sort -V | head -n 1)" != "$node_required" ]]; then
    echo ">> Node.js $node_engine is required (found: $node_version, from $(command -v node))"
    echo ">> Check your PATH (e.g. in '.local/env.sh') is not shadowing your active Node.js version"
    exit 1
  fi
elif [[ -n "$node_engine" ]]; then
  echo "WARNING: Node.js version not checked: unsupported 'engines.node' format ('$node_engine')"
fi

GITHUB_REPO="e-is/capacitor-bluetooth-serial"
DEVELOP_BRANCH="develop"

# Read parameters
skip_confirm=0
dry_run=0
version=""
release_description=""
for arg in "$@"; do
  case "$arg" in
    -y|--yes) skip_confirm=1 ;;
    --dry-run) dry_run=1 ;;
    -*) echo "Unknown option: $arg"; exit 1 ;;
    *)
      if [[ -z "$version" ]]; then version="$arg"
      elif [[ -z "$release_description" ]]; then release_description="$arg"
      else echo "Unexpected argument: $arg"; exit 1
      fi ;;
  esac
done

if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)[0-9]+)?$ ]]; then
  echo "Wrong version format"
  echo "Usage:"
  echo " > $0 <version> [<release_description>] [-y|--yes] [--dry-run]"
  echo "with:"
  echo " - version: x.y.z (or x.y.z-alphaN / -betaN / -rcN)"
  echo " - release_description: a comment on release"
  exit 1
fi
[[ -z "$release_description" ]] && release_description="Release $version"

package=$(node -p "require('./package.json').name") || exit 1
current=$(node -p "require('./package.json').version") || exit 1
major=${version%%.*}

# npm dist-tag: 'cap<major>' for a stable version, 'alpha', 'beta' or 'rc' for a pre-release
prerelease=false
npm_tag="cap${major}"
if [[ $version =~ -(alpha|beta|rc)[0-9]+$ ]]; then
  npm_tag="${BASH_REMATCH[1]}"
  prerelease=true
fi
npm_options="--tag $npm_tag"
[[ $dry_run -eq 1 ]] && npm_options="$npm_options --dry-run"

# Also tag 'latest', if this stable version is higher than the current 'latest'
latest=$(npm view "$package" dist-tags.latest 2>/dev/null)
set_latest=false
if [[ "$prerelease" == "false" ]]; then
  if [[ -z "$latest" || "$(printf '%s\n%s\n' "$latest" "$version" | sort -V | tail -n 1)" == "$version" ]]; then
    set_latest=true
  fi
fi

# Origin branch: the maintenance branch 'v<major>.x' if it exists, otherwise 'develop'
git fetch origin --tags || exit 1
branch_origin="$DEVELOP_BRANCH"
if git rev-parse -q --verify "refs/remotes/origin/v${major}.x" >/dev/null; then
  branch_origin="v${major}.x"
fi

# Checks
branch=$(git rev-parse --abbrev-ref HEAD)
if [[ "$branch" != "$branch_origin" ]]; then
  echo ">> Version $version must be released from the '$branch_origin' branch (current branch: $branch)"
  exit 1
fi
# On a maintenance branch, the code must already be at this major version (e.g. 'v7.x' must contain the
# Capacitor 7 migration, with version 7.x in package.json): never release a version from a branch of another major
if [[ "$branch_origin" != "$DEVELOP_BRANCH" && "${current%%.*}" != "$major" ]]; then
  echo ">> The '$branch_origin' branch is at version $current: it does not contain the $major.x code yet"
  echo ">> (e.g. merge the Capacitor $major migration into '$branch_origin' first)"
  exit 1
fi
# Changing the major version on develop requires a maintenance branch for the previous major
if [[ "$branch_origin" == "$DEVELOP_BRANCH" && "${current%%.*}" != "$major" ]] \
  && ! git rev-parse -q --verify "refs/remotes/origin/v${current%%.*}.x" >/dev/null; then
  echo ">> Cannot change the major version on '$DEVELOP_BRANCH' ($current -> $version) without a maintenance branch 'v${current%%.*}.x'"
  echo ">> Create it first: git push origin $DEVELOP_BRANCH:v${current%%.*}.x"
  exit 1
fi
# Ignored here:
# - '.local/': local settings, never committed by this script
# - 'package.json' and 'package-lock.json': the version may have been updated by hand (committed with the release)
uncommitted_excludes=(':!.local' ':!package.json' ':!package-lock.json')
if [[ -n $(git status --porcelain --untracked-files=no -- . "${uncommitted_excludes[@]}") ]]; then
  echo ">> There are uncommitted changes. Please commit (or stash) them before the release:"
  git status --short --untracked-files=no -- . "${uncommitted_excludes[@]}"
  exit 1
fi
if [[ "$(git rev-parse HEAD)" != "$(git rev-parse "origin/$branch_origin")" ]]; then
  echo ">> The '$branch_origin' branch is not up to date with 'origin/$branch_origin'"
  exit 1
fi
if git rev-parse -q --verify "refs/tags/$version" >/dev/null \
  || [[ -n "$(git ls-remote --tags origin "refs/tags/$version")" ]]; then
  echo ">> Git tag '$version' already exists"
  exit 1
fi
if [[ "$(npm view "$package@$version" version 2>/dev/null)" == "$version" ]]; then
  echo ">> Version $version already published on npm"
  exit 1
fi

# npm authentication
if [[ -n "$NPM_TOKEN" ]]; then
  npm set //registry.npmjs.org/:_authToken "${NPM_TOKEN}" || exit 1
fi
# Not logged in: run 'npm login' (interactive terminal only)
if ! npm whoami >/dev/null 2>&1; then
  if [[ -t 0 ]]; then
    echo "Not logged in to npm: running 'npm login'..."
    npm login || exit 1
  fi
  if ! npm whoami >/dev/null 2>&1; then
    echo ">> Not logged in to npm. Run 'npm login', or set NPM_TOKEN (e.g. in '.local/env.sh')"
    exit 1
  fi
fi
echo "- npm user: $(npm whoami)"

# GitHub: check the tools and the token now (the GitHub release is created at the very end, after the npm publish)
if [[ $dry_run -eq 0 ]]; then
  if [[ -z "$GITHUB_TOKEN" ]]; then
    echo "WARNING: GITHUB_TOKEN not set: the GitHub release will NOT be created"
  else
    for cmd in jq curl; do
      if ! command -v "$cmd" >/dev/null 2>&1; then
        echo ">> '$cmd' is required to create the GitHub release. Install it, or unset GITHUB_TOKEN"
        exit 1
      fi
    done
    response=$(curl -s -w '\n%{http_code}' \
      -H "Authorization: Bearer ${GITHUB_TOKEN}" \
      -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/${GITHUB_REPO}")
    http_code="${response##*$'\n'}"
    if [[ "$http_code" != "200" ]]; then
      echo ">> GITHUB_TOKEN is invalid, expired, or has no access to '${GITHUB_REPO}' (HTTP $http_code)"
      exit 1
    fi
    if [[ "$(jq -r '.permissions.push' <<< "${response%$'\n'*}" 2>/dev/null)" == "false" ]]; then
      echo ">> GITHUB_TOKEN has no write access to '${GITHUB_REPO}' (required to create the GitHub release)"
      exit 1
    fi
  fi
fi

echo "----------------------------------"
echo "- Package:         $package"
echo "- Current version: $current"
echo "- Release version: $version"
echo "- Description:     $release_description"
echo "- Branch:          $branch_origin"
echo "- npm dist-tags:   $npm_tag$([[ "$set_latest" == "true" ]] && echo ", latest") (current latest: ${latest:-none})"
echo "----------------------------------"
if [[ $skip_confirm -eq 0 ]]; then
  read -r -p "Is this correct? [y/N] " response
  [[ ! "$response" =~ ^(yes|y|Y)$ ]] && exit 1
fi

# Release stage, used on exit:
#  - build       : files are being changed (restored on failure)
#  - published   : published on npm, with the 'cap<major>' (or pre-release) dist-tag
#  - dist-tagged : also tagged 'latest' on npm (if needed)
#  - pushed      : git commit and tag pushed
#  - merged      : merged into master (if needed)
stage="check"
backup_dir=""

# Restore the files changed by the release (package files: as they were before, with the changes made by hand, if any)
restore_files() {
  git checkout -- README.md dist || return 1
  git clean -fdq -- dist || return 1
  cp "$backup_dir/package.json" "$backup_dir/package-lock.json" . || return 1
}

# Print the remaining steps, when the release failed after the npm publish
print_remaining_steps() {
  echo "----------------------------------"
  echo ">> Version $version is published on npm, but the release is not finished"
  echo ">> (a new run would stop with 'already published'). Remaining steps (skip those already done):"
  if [[ "$stage" == "published" && "$set_latest" == "true" ]]; then
    echo "  npm dist-tag add $package@$version latest"
  fi
  if [[ "$stage" == "published" || "$stage" == "dist-tagged" ]]; then
    echo "  git add -A -- package.json package-lock.json README.md dist"
    echo "  git commit -m \"Release $version\""
    echo "  git tag -a $version -m \"$release_description\""
    echo "  git push --atomic origin $branch_origin refs/tags/$version"
  fi
  if [[ "$stage" != "merged" && "$prerelease" == "false" && "$branch_origin" == "$DEVELOP_BRANCH" ]]; then
    echo "  git checkout master && git pull --ff-only origin master"
    echo "  git merge --no-ff --no-edit -m \"Release $version\" $version && git push origin master"
    echo "  git checkout $branch_origin"
  fi
  echo "  Create the GitHub release from the tag '$version':"
  echo "  https://github.com/${GITHUB_REPO}/releases/new?tag=${version}"
  echo "----------------------------------"
}

on_exit() {
  local status=$?
  if [[ $status -ne 0 ]]; then
    case "$stage" in
      build)
        echo ">> Release failed: restoring the files changed by the release..."
        restore_files || echo ">> Restore failed: run 'git checkout -- README.md dist' and check package.json"
        ;;
      published|dist-tagged|pushed|merged)
        print_remaining_steps
        ;;
    esac
  fi
  [[ -n "$backup_dir" ]] && rm -rf "$backup_dir"
}
trap on_exit EXIT
trap 'exit 130' INT TERM

echo "----------------------------------"
echo "- Install dependencies..."
echo "----------------------------------"
# Before any change: fails if package.json and package-lock.json are not in sync
if ! npm ci; then
  echo ">> 'npm ci' failed. If package.json and package-lock.json are not in sync,"
  echo ">> run 'npm install', then commit package-lock.json"
  exit 1
fi

echo "----------------------------------"
echo "- Update version..."
echo "----------------------------------"
# Keep a copy of the package files (restored after a dry run or a failure, with the changes made by hand, if any)
backup_dir=$(mktemp -d) || exit 1
cp package.json package-lock.json "$backup_dir/" || exit 1
stage="build"
# Also when the version is already set by hand: keep package-lock.json in sync
npm version "$version" --no-git-tag-version --allow-same-version || exit 1

echo "----------------------------------"
echo "- Build..."
echo "----------------------------------"
npm run build || exit 1
npm test || exit 1

echo "----------------------------------"
echo "- Publish to npm..."
echo "----------------------------------"
# --ignore-scripts: the build has already been done above (skip 'prepublishOnly')
npm publish --access public --ignore-scripts $npm_options || exit 1

if [[ $dry_run -eq 1 ]]; then
  echo "----------------------------------"
  echo "- Dry run OK. Restoring files..."
  echo "----------------------------------"
  restore_files || exit 1
  exit 0
fi

stage="published"
if [[ "$set_latest" == "true" ]]; then
  npm dist-tag add "$package@$version" latest || exit 1
fi
stage="dist-tagged"

echo "----------------------------------"
echo "- Git commit, tag and push..."
echo "----------------------------------"
# Add the release files explicitly (never 'git commit -a': '.local/env.sh' holds secrets)
git add -A -- package.json package-lock.json README.md dist || exit 1
if git diff --cached --quiet; then
  # E.g. the version was already committed by hand, and the build gives the same files
  echo "Nothing to commit: the release tag will be put on the current commit"
else
  git commit -m "Release $version" || exit 1
fi
git tag -a "$version" -m "$release_description" || exit 1

# Push the branch and the tag together (atomic: both or none), before anything else
git push --atomic origin "$branch_origin" "refs/tags/$version" || exit 1
stage="pushed"

# Merge into master (stable versions released from develop only, never from a maintenance branch 'v<major>.x')
if [[ "$prerelease" == "false" && "$branch_origin" == "$DEVELOP_BRANCH" ]]; then
  # A checkout silently overwrites the ignored files (e.g. '.local/env.sh') that are tracked on the other
  # branch: refuse if any ignored local file is tracked on master
  overwritten=$(comm -12 <(git ls-files --others --ignored --exclude-standard | sort) \
                         <(git ls-tree -r --name-only origin/master | sort))
  if [[ -n "$overwritten" ]]; then
    echo ">> Cannot checkout 'master': these local (ignored) files are tracked on 'master', and would be overwritten:"
    echo "$overwritten"
    exit 1
  fi
  git checkout master || exit 1
  git pull --ff-only origin master || exit 1
  git merge --no-ff --no-edit -m "Release $version" "$version" || exit 1
  git push origin master || exit 1
  git checkout "$branch_origin" || exit 1
fi
stage="merged"

if [[ -n "$GITHUB_TOKEN" ]]; then
  echo "----------------------------------"
  echo "- Create GitHub release..."
  echo "----------------------------------"
  payload=$(jq -n --arg tag "$version" --arg name "$version" --arg body "$release_description" \
    --argjson prerelease "$prerelease" --arg make_latest "$set_latest" \
    '{tag_name: $tag, name: $name, body: $body, prerelease: $prerelease, make_latest: $make_latest, generate_release_notes: true}') || exit 1
  http_code=$(curl -s -o /tmp/github-release-$$.json -w "%{http_code}" -X POST \
    -H "Authorization: Bearer ${GITHUB_TOKEN}" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/${GITHUB_REPO}/releases" \
    -d "$payload")
  if [[ "$http_code" != "201" ]]; then
    echo ">> Failed to create the GitHub release (HTTP $http_code):"
    jq -r '.message // .' /tmp/github-release-$$.json 2>/dev/null
    rm -f /tmp/github-release-$$.json
    exit 1
  fi
  echo "GitHub release: $(jq -r '.html_url' /tmp/github-release-$$.json)"
  rm -f /tmp/github-release-$$.json
fi

echo "----------------------------------"
echo "- Release $version OK"
echo "----------------------------------"

# Maintenance branch: the fixes must be merged forward, into the next major branch
if [[ "$branch_origin" != "$DEVELOP_BRANCH" ]]; then
  next_branch="$DEVELOP_BRANCH"
  for next_major in $(seq $((major + 1)) $((major + 5))); do
    if git rev-parse -q --verify "refs/remotes/origin/v${next_major}.x" >/dev/null; then
      next_branch="v${next_major}.x"
      break
    fi
  done
  echo "Next step: merge '$branch_origin' into '$next_branch' (keep the version of '$next_branch' in package.json):"
  echo "  git checkout $next_branch && git pull && git merge --no-ff $branch_origin && git push origin $next_branch"
fi
