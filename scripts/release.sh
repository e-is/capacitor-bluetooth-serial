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
#  - GITHUB_TOKEN : GitHub token, to create the GitHub release (skipped if not set)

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
if [[ -z "$GITHUB_TOKEN" && $dry_run -eq 0 ]]; then
  echo "WARNING: GITHUB_TOKEN not set: the GitHub release will NOT be created"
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

echo "----------------------------------"
echo "- Update version..."
echo "----------------------------------"
# Keep a copy of the package files (restored after a dry run, with the changes made by hand, if any)
backup_dir=$(mktemp -d) || exit 1
cp package.json package-lock.json "$backup_dir/" || exit 1
# Also when the version is already set by hand: keep package-lock.json in sync
npm version "$version" --no-git-tag-version --allow-same-version || exit 1

echo "----------------------------------"
echo "- Build..."
echo "----------------------------------"
npm ci || exit 1
npm run build || exit 1
npm test || exit 1

echo "----------------------------------"
echo "- Publish to npm..."
echo "----------------------------------"
# --ignore-scripts: the build has already been done above (skip 'prepublishOnly')
npm publish --access public --ignore-scripts $npm_options || exit 1
if [[ "$set_latest" == "true" && $dry_run -eq 0 ]]; then
  npm dist-tag add "$package@$version" latest || exit 1
fi

if [[ $dry_run -eq 1 ]]; then
  echo "----------------------------------"
  echo "- Dry run OK. Restoring files..."
  echo "----------------------------------"
  git checkout -- README.md dist || exit 1
  git clean -fdq -- dist || exit 1
  cp "$backup_dir/package.json" "$backup_dir/package-lock.json" . || exit 1
  rm -rf "$backup_dir"
  exit 0
fi

echo "----------------------------------"
echo "- Git commit, tag and push..."
echo "----------------------------------"
# Add the release files explicitly (never 'git commit -a': '.local/env.sh' holds secrets)
rm -rf "$backup_dir"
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

# Merge into master (stable versions released from develop only, never from a maintenance branch 'v<major>.x')
if [[ "$prerelease" == "false" && "$branch_origin" == "$DEVELOP_BRANCH" ]]; then
  # A checkout silently overwrites the ignored files (e.g. '.local/env.sh') that are tracked on the other
  # branch: refuse if any ignored local file is tracked on master
  overwritten=$(comm -12 <(git ls-files --others --ignored --exclude-standard | sort) \
                         <(git ls-tree -r --name-only origin/master | sort))
  if [[ -n "$overwritten" ]]; then
    echo ">> Cannot checkout 'master': these local (ignored) files are tracked on 'master', and would be overwritten:"
    echo "$overwritten"
    echo ">> Release $version is published and pushed: merge '$version' into 'master' manually"
    exit 1
  fi
  git checkout master || exit 1
  git pull --ff-only origin master || exit 1
  git merge --no-ff --no-edit -m "Release $version" "$version" || exit 1
  git push origin master || exit 1
  git checkout "$branch_origin" || exit 1
fi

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
    echo ">> npm and git are done: create the GitHub release manually, from the tag '$version'"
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
