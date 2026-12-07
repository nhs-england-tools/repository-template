#!/usr/bin/env bash

set -euo pipefail

# Create, resume or publish the GitHub release of a merged pull request. The
# 'draft' action leaves a draft release at the merge commit, or reports that
# the release is already published. The 'publish' action makes the draft
# public once the project artefacts are published. Run both as steps of
# './.github/workflows/cicd-2-publish.yaml'.
#
# Usage:
#   $ [options] ./scripts/cicd/create-release.sh draft|publish
#
# Options:
#   GITHUB_REPOSITORY=owner/repository
#       Repository of the release, required
#   VERSION=tag
#       Release tag, required
#   MERGE_SHA=commit
#       Full lower-case ID of the merge commit, required
#   GITHUB_OUTPUT=file
#       Step output file, required by 'draft', which writes 'state=draft' or
#       'state=published' to it
#   GITHUB_TOKEN=token
#       Token with 'contents: write', read by gh
#   VERBOSE=true
#       Show all the executed commands, default is 'false'
#
# Exit codes:
#   0 - The release is a draft at the merge commit, or it is published and its
#       tag resolves to the merge commit
#   1 - An input is invalid, a GitHub call failed, or the tag is not at the
#       merge commit
#
# Notes:
#   1) The script never moves or deletes a release or a tag. Drafts for other
#      commits are left alone.
#   2) GitHub picks the Latest release by commit date, so publishing an older
#      merge late does not make it Latest.

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/github-actions.lib.sh"

# Run the requested action after validating the inputs.
# Arguments:
#   $1=[action, 'draft' or 'publish']
function main() {

  local action="${1:-}"
  case "$action" in
    draft|publish) ;;
    "")
      print-diagnostic error "Usage: create-release.sh draft|publish"
      return 1
      ;;
    *)
      print-diagnostic error "Unrecognised action: $action, use draft or publish"
      return 1
      ;;
  esac
  release-validate-inputs "$action" || return "$?"
  if [[ "$action" == draft ]]; then
    release-draft || return "$?"
  else
    release-publish || return "$?"
  fi

  return 0
}

# Leave a draft release at the merge commit, unless the release is published.
function release-draft() {

  local releases state=draft
  releases="$(release-list)" || return "$?"
  release-check-tag || return "$?"
  if jq -e 'any(.[]; .draft == false)' <<< "$releases" > /dev/null; then
    echo "Release $VERSION is already published"
    state=published
  elif [[ -n "$(release-draft-id "$releases")" ]]; then
    echo "Resuming draft release $VERSION at $MERGE_SHA"
  elif ! gh release create "$VERSION" --draft \
    --repo "$GITHUB_REPOSITORY" \
    --target "$MERGE_SHA" \
    --title "Release $VERSION" \
    --notes "Release of $VERSION"; then
    print-diagnostic error "Could not create draft release $VERSION"
    return 1
  fi
  printf 'state=%s\n' "$state" >> "$GITHUB_OUTPUT"

  return 0
}

# Make the draft release public, unless it is already published.
function release-publish() {

  local releases id
  releases="$(release-list)" || return "$?"
  release-check-tag || return "$?"
  if jq -e 'any(.[]; .draft == false)' <<< "$releases" > /dev/null; then
    echo "Release $VERSION is already published"
    return 0
  fi
  id="$(release-draft-id "$releases")"
  if [[ -z "$id" ]]; then
    print-diagnostic error "No draft release $VERSION at $MERGE_SHA to publish"
    return 1
  fi
  # 'legacy' orders the Latest release by commit date
  if ! gh api -X PATCH "repos/$GITHUB_REPOSITORY/releases/$id" \
    -F draft=false -f make_latest=legacy > /dev/null; then
    print-diagnostic error "Could not publish release $VERSION"
    return 1
  fi
  release-check-tag || return "$?"
  echo "Published release $VERSION at $MERGE_SHA"

  return 0
}

# ==============================================================================

# Check the inputs before any call to GitHub.
# Arguments:
#   $1=[action, 'draft' or 'publish']
function release-validate-inputs() {

  local action="$1"
  if [[ ! "${GITHUB_REPOSITORY:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    print-diagnostic error "GITHUB_REPOSITORY must be in the owner/repository form, got '${GITHUB_REPOSITORY:-}'"
    return 1
  fi
  if [[ -z "${VERSION:-}" ]] || ! git check-ref-format "refs/tags/$VERSION"; then
    print-diagnostic error "VERSION must be a valid tag name, got '${VERSION:-}'"
    return 1
  fi
  if [[ ! "${MERGE_SHA:-}" =~ ^[0-9a-f]{40}$ ]]; then
    print-diagnostic error "MERGE_SHA must be a full lower-case commit ID, got '${MERGE_SHA:-}'"
    return 1
  fi
  if [[ "$action" == draft && -z "${GITHUB_OUTPUT:-}" ]]; then
    print-diagnostic error "GITHUB_OUTPUT must be set for the draft action"
    return 1
  fi

  return 0
}

# Print the releases, drafts included, that use the VERSION tag as JSON.
function release-list() {

  local response
  if ! response="$(gh api --paginate --slurp "repos/$GITHUB_REPOSITORY/releases?per_page=100")"; then
    print-diagnostic error "Could not list the releases of $GITHUB_REPOSITORY"
    return 1
  fi
  if ! jq -ce --arg tag "$VERSION" '[.[][] | select(.tag_name == $tag)]' <<< "$response" 2> /dev/null; then
    print-diagnostic error "Invalid release list response for $GITHUB_REPOSITORY"
    return 1
  fi

  return 0
}

# Print the ID of the draft release at the merge commit, or nothing.
# Arguments:
#   $1=[releases JSON from release-list]
function release-draft-id() {

  local releases="$1"
  jq -r --arg sha "$MERGE_SHA" \
    'first(.[] | select(.draft and .target_commitish == $sha) | .id) // empty' <<< "$releases"

  return 0
}

# Fail when the VERSION tag exists but does not resolve to the merge commit.
# Annotated tags are peeled to their commit.
function release-check-tag() {

  local response commit
  # GraphQL variables are bound by gh, not expanded by Bash
  # shellcheck disable=SC2016
  if ! response="$(gh api graphql \
    -f query='query($owner:String!,$repo:String!,$ref:String!,$expression:String!) {
      repository(owner:$owner,name:$repo) {
        ref(qualifiedName:$ref) { name }
        object(expression:$expression) { __typename ... on Commit { oid } }
      }
    }' \
    -f owner="${GITHUB_REPOSITORY%%/*}" -f repo="${GITHUB_REPOSITORY#*/}" \
    -f ref="refs/tags/$VERSION" -f expression="refs/tags/$VERSION^{commit}")"; then
    print-diagnostic error "Could not look up tag $VERSION"
    return 1
  fi
  if ! commit="$(jq -er '.data.repository
    | if .ref == null then "" elif .object.__typename == "Commit" then .object.oid else error end' \
    <<< "$response" 2> /dev/null)"; then
    print-diagnostic error "Tag $VERSION does not resolve to a commit"
    return 1
  fi
  if [[ -n "$commit" && "$commit" != "$MERGE_SHA" ]]; then
    print-diagnostic error "Tag $VERSION resolves to $commit, not merge commit $MERGE_SHA"
    return 1
  fi

  return 0
}

# ==============================================================================

# Check whether the supplied argument represents a true boolean value.
# Arguments:
#   $1=[value to evaluate]
function is-arg-true() {

  local value="$1"
  if [[ "$value" =~ ^(true|yes|y|on|1|TRUE|YES|Y|ON)$ ]]; then
    return 0
  else
    return 1
  fi
}

# ==============================================================================

is-arg-true "${VERBOSE:-false}" && set -x

main "$@"

exit 0
