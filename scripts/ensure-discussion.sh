#!/usr/bin/env bash
# Make sure a release has an Announcements discussion. Idempotent and non-fatal.
#   ensure-discussion.sh <tag>        (env: GH_TOKEN, GITHUB_REPOSITORY, DRY_RUN=1 to skip writes)
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:?usage: ensure-discussion.sh <tag>}"
REPO="${GITHUB_REPOSITORY:-imRahul05/vela}"
OWNER="${REPO%/*}"; NAME="${REPO#*/}"
TITLE="Vela $TAG"
MARK="<!-- vela-release-announcement -->"
NOTES="build/release-notes.md"
BODY_FILE="$(mktemp)"

warn() { echo "::warning::Announcements discussion: $*"; }

main() {
  # 1. A discussion already attached to the release (made by --discussion-category) is enough.
  local rel_url
  rel_url="$(gh api "repos/$REPO/releases/tags/$TAG" --jq '.discussion_url // empty')" || return 1
  if [ -n "$rel_url" ]; then
    echo "Release $TAG already has a discussion: $rel_url"
    return 0
  fi

  # 2. Repo and category ids.
  local ids repo_id cat_id
  ids="$(gh api graphql -f owner="$OWNER" -f name="$NAME" -f query='
    query($owner:String!,$name:String!){ repository(owner:$owner,name:$name){
      id discussionCategories(first:25){ nodes{ id slug } } } }')" || return 1
  repo_id="$(jq -r '.data.repository.id' <<<"$ids")"
  cat_id="$(jq -r '.data.repository.discussionCategories.nodes[] | select(.slug=="announcements") | .id' <<<"$ids")"
  if [ -z "$repo_id" ] || [ -z "$cat_id" ]; then warn "Announcements category not found"; return 1; fi

  # 3. Body: the release notes plus a download link.
  if [ -f "$NOTES" ]; then cp "$NOTES" "$BODY_FILE"; else
    gh release view "$TAG" --json body --jq .body > "$BODY_FILE" || return 1
  fi
  printf '\n\nDownload: https://github.com/%s/releases/tag/%s\n\n%s\n' "$REPO" "$TAG" "$MARK" >> "$BODY_FILE"

  # 4. Existing discussion with this exact title in the category?
  local found disc_id disc_body
  found="$(gh api graphql -f owner="$OWNER" -f name="$NAME" -f cat="$cat_id" -f query='
    query($owner:String!,$name:String!,$cat:ID!){ repository(owner:$owner,name:$name){
      discussions(first:50,categoryId:$cat,orderBy:{field:CREATED_AT,direction:DESC}){
        nodes{ id number title body url } } } }' \
    | jq -c --arg t "$TITLE" '[.data.repository.discussions.nodes[] | select(.title==$t)][0] // empty')" || return 1

  if [ -n "$found" ]; then
    disc_id="$(jq -r .id <<<"$found")"
    disc_body="$(jq -r .body <<<"$found")"
    if ! grep -qF "$MARK" <<<"$disc_body"; then
      echo "Discussion '$TITLE' exists and was not created by this workflow; leaving it alone."
      return 0
    fi
    if [ "$disc_body" = "$(cat "$BODY_FILE")" ]; then echo "Discussion '$TITLE' is up to date."; return 0; fi
    if [ "${DRY_RUN:-}" = "1" ]; then echo "[dry-run] would update discussion $(jq -r .url <<<"$found")"; return 0; fi
    gh api graphql -f id="$disc_id" -F body=@"$BODY_FILE" -f query='
      mutation($id:ID!,$body:String!){ updateDiscussion(input:{discussionId:$id,body:$body}){ discussion{ url } } }' \
      --jq '.data.updateDiscussion.discussion.url' || return 1
    return 0
  fi

  if [ "${DRY_RUN:-}" = "1" ]; then
    echo "[dry-run] would create discussion '$TITLE' in category announcements ($cat_id), body $(wc -c < "$BODY_FILE") bytes"
    return 0
  fi
  gh api graphql -f repo="$repo_id" -f cat="$cat_id" -f title="$TITLE" -F body=@"$BODY_FILE" -f query='
    mutation($repo:ID!,$cat:ID!,$title:String!,$body:String!){
      createDiscussion(input:{repositoryId:$repo,categoryId:$cat,title:$title,body:$body}){ discussion{ url } } }' \
    --jq '.data.createDiscussion.discussion.url' || return 1
}

main || warn "could not ensure discussion for $TAG (release itself is unaffected)"
rm -f "$BODY_FILE"
exit 0
