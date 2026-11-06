#!/bin/bash
# Usage: ./create_list.sh <recipe> <block|allow>
#   ./create_list.sh ublock block
#   ./create_list.sh mum-and-dad allow

set -euo pipefail   # stop on errors, unset vars, and failed pipes

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"            # folder this script lives in
RECIPE="${1:?Usage: $0 <recipe> <block|allow>}"         # first argument: recipe name
LIST_TYPE="${2:?Usage: $0 <recipe> <block|allow>}"      # second argument: list type
EXPIRES_DAYS="${EXPIRES_DAYS:-14}"                                      # optional env var, default 14
RECIPE_FILE="$SCRIPT_DIR/../recipes/${RECIPE}.${LIST_TYPE}.urls"   # router.block.urls, router.allow.urls
OUTPUT="$SCRIPT_DIR/../dist/${RECIPE//-/_}_${LIST_TYPE}list.txt"         # router_blocklist.txt, router_allowlist.txt
TMPFILE=$(mktemp)
trap 'rm -f "$TMPFILE"' EXIT   # temp file is cleaned up even if the script fails

source "$SCRIPT_DIR/../../lib/filterlist_helpers.sh"

# Only accept the two list types we know how to build
case "$LIST_TYPE" in
  block|allow) ;;   # valid — do nothing
  *) echo "Error: list type must be 'block' or 'allow' (got '$LIST_TYPE')" >&2; exit 1 ;;
esac

echo "Fetching and merging ${LIST_TYPE} list for recipe '$RECIPE'..."
# Make sure the recipe exists before fetching anything
if [[ ! -f "$RECIPE_FILE" ]]; then
  echo "Error: recipe not found: $RECIPE_FILE" >&2
  exit 1
fi

# Expires must be a positive whole number of days
if [[ ! "$EXPIRES_DAYS" =~ ^[1-9][0-9]*$ ]]; then
  echo "Error: EXPIRES_DAYS must be a positive integer (got '$EXPIRES_DAYS')" >&2
  exit 1
fi

# Singular/plural for the header: "1 day" vs "7 days"
(( EXPIRES_DAYS == 1 )) && EXPIRES_UNIT="day" || EXPIRES_UNIT="days"

echo "Creating merged ${LIST_TYPE} list for recipe '$RECIPE'..."

# Read URLs from the recipe, skipping blank lines and # comments
while IFS= read -r url || [[ -n "$url" ]]; do
  [[ -z "$url" || "$url" == \#* ]] && continue

  # Replace {{SHA}} with the last *pushed* commit that touched this file,
  # so the merged list is pinned to an exact, fetchable version.
  if [[ "$url" == *"{{SHA}}"* ]]; then
    # Path after {{SHA}}/ is the file's path within the repo
    repo_path="${url#*\{\{SHA\}\}/}"
    # origin/main = what GitHub actually has; a local-only commit would 404
    sha="$(git -C "$SCRIPT_DIR" log -1 --format=%H origin/main -- "../../$repo_path")"

    # No commit found = file not pushed yet, or origin/main is stale
    if [[ -z "$sha" ]]; then
      echo "Error: no pushed commit found for $repo_path (did you push and git fetch?)" >&2
      exit 1
    fi

    url="${url//\{\{SHA\}\}/$sha}"
  fi

  # Normalize GitHub "Raw button" links (github.com/USER/REPO/raw/REF/PATH)
  # to the direct form (raw.githubusercontent.com/USER/REPO/REF/PATH),
  # so recipes work no matter which way the URL was copied.
  url="$(sed -E 's#^https://github\.com/([^/]+)/([^/]+)/raw/#https://raw.githubusercontent.com/\1/\2/#' <<< "$url")"

  fetch_filterlist "$url" "$TMPFILE"
done < "$RECIPE_FILE"

echo "Fetching and merging complete."

echo "Removing BOMs and format headers..."
strip_format_headers "$TMPFILE"

# Safety net: remove any list-level metadata that survived further down in a
# source file, so ours is the only "! Title:"/"! Expires:" in the merged output.
echo "Removing leftover upstream metadata..."
strip_list_metadata "$TMPFILE"

# uBO: single-pipe hostname anchors (meant for DNS) → double-pipe domain anchors
#   @@|example.com^  →  @@||example.com^
#   |example.com^    →  ||example.com^
sed -i -E 's/^(@@)?\|([^|])/\1||\2/' "$TMPFILE"

# ${LIST_TYPE^} capitalizes the first letter: block → Block, allow → Allow
LIST_LABEL="${LIST_TYPE^}"

# Human-friendly title per recipe. Add a case for each recipe you create;
# anything unlisted falls back to the raw recipe name.
case "$RECIPE" in
  mega-list)      LIST_TITLE="Pixiekat's Mega ${LIST_LABEL} List (Ublock)" ;;
  mum-and-dad) LIST_TITLE="Pixiekat's ${LIST_LABEL} List for Mum & Dad (Ublock)" ;;
  pro)         LIST_TITLE="Pixiekat's ${LIST_LABEL} List - Pro (Ublock)" ;;
  extreme)     LIST_TITLE="Pixiekat's ${LIST_LABEL} List - Extreme (Ublock)" ;;
  *)           LIST_TITLE="Pixiekat's ${LIST_LABEL} List ($RECIPE)" ;;
esac

# Does output directory exist? If not, create it. This is needed for the GitHub Actions workflow, which runs in a fresh container and has no dist/ folder yet.
if [[ ! -d "$(dirname "$OUTPUT")" ]]; then
  echo "Creating output directory..."
  mkdir -p "$(dirname "$OUTPUT")"
fi

# 1) Write metadata to OUTPUT (not to TMPFILE)
echo "Prepending metadata..."
cat <<EOF > "$OUTPUT"
! Title: $LIST_TITLE
! Version: $(date -u +"%Y-%m-%dT%H:%M:%SZ")
! Expires: ${EXPIRES_DAYS} ${EXPIRES_UNIT}
! Homepage: https://codeberg.org/pixiekat/filterlists
! Description: Pixiekat's merged ${LIST_TYPE} list for uBlock Origin ($RECIPE recipe)
EOF

# 2) Dedupe and append under the header
echo "Removing duplicate rules while preserving order..."
dedupe_rules_only "$TMPFILE" >> "$OUTPUT"

# No manual rm needed: the trap at the top deletes TMPFILE on exit,
# even if something above fails partway through.
echo "Merged ${LIST_TYPE} list written to $OUTPUT"
