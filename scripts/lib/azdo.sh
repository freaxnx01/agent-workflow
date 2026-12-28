#!/usr/bin/env bash
#
# azdo.sh — sourced, not executed.
#
# Azure DevOps query primitives shared by every command's `## Azure DevOps`
# section. The recipe is ~150 lines of prompt in commands/issues.md; putting it
# in twelve more markdown files would duplicate it twelve times, and the live
# run behind #386 found five defects in the single existing copy, four of them
# silent. Here a fix lands once.
#
# Lives beside detect-forge.sh, which every command already sources. Requires
# AZDO_ORG / AZDO_PROJECT / AZDO_REPO — set those with resolve_azdo_context.
#
#   azdo_org_url        echoes https://dev.azure.com/<org>
#   azdo_project_url_path
#                       echoes https://dev.azure.com/<org>/<project, percent-encoded>
#   azdo_create_markdown_item <type> <title> <area> <tags> <description-file>
#                       creates a work item whose System.Description is Markdown,
#                       and echoes its new id
#   azdo_comment_markdown <id> <text-file>
#                       posts a Markdown comment to the work item
#   azdo_description_format <id>
#                       echoes `markdown` or `html` — the stored format of the
#                       item's System.Description
#   azdo_set_markdown_description <id> <body-file> [expected_rev]
#                       writes System.Description as Markdown, echoes it back;
#                       guarded by the revision it reads unless [expected_rev]
#                       overrides it (exit 64 if the item has moved on)
#   azdo_description_row <id>
#                       echoes {"rev": N, "description": "..."} from ONE read, so
#                       a caller can guard its write with the rev it composed from
#   azdo_closed_states  echoes "'A','B'" — the project's closed state names
#   azdo_wiql <query>   echoes matching work-item ids, one per line
#   azdo_iteration_dates
#                       echoes every iteration, root included, parents before
#                       children, as <System.IterationPath><TAB><finish date>
#   azdo_iteration_clause <path>
#                       echoes the WIQL condition scoping a query to <path>
#                       (nothing for an empty <path>)
#   azdo_tag_adder <id> <tag>
#                       echoes the uniqueName of the identity that most recently
#                       added <tag> (exit 64 if no revision has it)
#   azdo_latest_rev <id>
#                       echoes the highest revision number of the work item
#   azdo_set_tags <id> <tags> [expected_rev]
#                       with [expected_rev] the write is conditional on that
#                       revision (exit 64 if the item has moved on); opt-in,
#                       since this function has no read of its own
#   azdo_add_tag <id> <tag> [expected_rev]
#   azdo_remove_tag <id> <tag> [expected_rev]
#                       guarded by the revision THEY READ unless [expected_rev]
#                       overrides it (exit 64 if the item has moved on)
#   azdo_ensure_tag <tag>...
#                       creates the project's definition of each <tag> through the
#                       Tagging API; an existing one counts as success
#   azdo_editors_since_tag <id> <tag>
#                       echoes the unique identities of every revision after
#                       that addition, one per line (exit 64 if no revision has
#                       the tag)
#
# Exit codes:
#   0  success, including a query that legitimately matched nothing
#   1  error (the underlying az stderr is passed through); for azdo_description_row
#      also a response without `fields` or an integer `rev`
#   2  meaning depends on the function:
#        - azdo_wiql: the Area Path in the query does not exist (TF51011)
#        - azdo_set_description, azdo_set_markdown_description,
#          azdo_description_format, azdo_comment, azdo_add_tag,
#          azdo_remove_tag, _azdo_edit_tags, azdo_tag_adder,
#          azdo_editors_since_tag: a usage error (missing/malformed arguments)
#   64 azdo_tag_adder, azdo_editors_since_tag: the tag is in no revision of the
#      work item. azdo_set_tags (when given an expected revision), azdo_add_tag,
#      azdo_remove_tag, _azdo_edit_tags, azdo_set_description,
#      azdo_set_markdown_description: a revision conflict
#      (TestPatchOperationFailedException) -- the item moved on since the
#      revision the write guarded against. Never retried internally; the
#      caller decides (#500).
#
# One failure IS retried internally, once: a tag write (azdo_set_tags, and so
# azdo_add_tag / azdo_remove_tag, and azdo_create_markdown_item) rejected with
# TagDefinitionNotFoundException. That rejection applies nothing, so resending
# the identical body -- its `test` on /rev included -- cannot write twice and
# cannot mask a conflict; #500 is about conflicts, which still surface as 64.
# See _azdo_retry_after_tag_heal.
#
# Callers must CAPTURE the status rather than calling bare. Sourcing this file
# applies `set -e` to the caller (as detect-forge.sh already does), so a bare
# `azdo_wiql ...` kills the shell on exit 2 before the caller can distinguish it
# from an empty result -- which is the entire point of that exit code. The
# worked example below is for the query functions (currently just azdo_wiql)
# only -- a writer's exit 2 is a usage bug in the caller, not a missing Area
# Path:
#
#   rc=0; ids=$(azdo_wiql "$q") || rc=$?
#   case $rc in
#     0) ;;                                   # rows, or a legitimate none
#     2) echo "no Area Path matching $AZDO_REPO" >&2 ;;
#     *) exit 1 ;;
#   esac
#
# Every shape here was verified against live organizations; see
# docs/ai-notes/2026-09-22-ado-manual-test-run.md.
set -euo pipefail
IFS=$'\n\t'

azdo_org_url() {
  : "${AZDO_ORG:?AZDO_ORG must be set — call resolve_azdo_context first}"
  printf 'https://dev.azure.com/%s' "$AZDO_ORG"
}

# _azdo_urlquote <text>  echoes <text> percent-encoded for one URL path segment.
_azdo_urlquote() {
  python3 -c 'import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

# azdo_project_url_path  echoes <org url>/<project, percent-encoded>.
#
# A project name may contain a SPACE — `Contoso Project` is an ordinary name —
# so every project-scoped URL has to be built through here rather than
# interpolated, or curl receives two arguments and the request never happens.
azdo_project_url_path() {
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  printf '%s/%s' "$(azdo_org_url)" "$(_azdo_urlquote "$AZDO_PROJECT")"
}

# azdo_create_markdown_item <type> <title> <area> <tags> <description-file>
# creates one work item and echoes its new id.
#
# The description is read from a FILE, not an argument, and the serialised patch
# goes to curl as a file too (`--data-binary @`): a migrated GitHub issue body
# runs to tens of kilobytes and carries quotes, backslashes and fenced code
# blocks, so a file keeps it off every argv on the way through. One argument
# cannot hold it — Linux caps a single argv entry at 128 KiB, and
# `json.dumps` escapes every non-ASCII character to six bytes, so a 37 KB body
# of CJK or emoji would pass that cap and the create would die with "Argument
# list too long" before curl ran.
#
# System.Description is an HTML field by default, which would turn that body
# into mangled markup. The fourth op
# `{"op":"add","path":"/multilineFieldsFormat/System.Description","value":"Markdown"}`
# switches the field to Markdown for this item, so the body is stored verbatim —
# verified against a live project (see docs/superpowers/specs/
# 2026-11-23-migrate-gh-issues-to-azdo-design.md). It must be sent IN THE SAME
# create patch; the format is a property of the item.
#
# <tags> is the semicolon-delimited string System.Tags takes. Empty omits the op
# entirely rather than writing an empty value.
#
# Unlike the PATCH writers this URL is PROJECT-scoped: a create has no id yet,
# so the project is what says where the item lands.
#
# A tag in <tags> that has no usable definition is created and the create sent
# once more (see _azdo_retry_after_tag_heal).
#
# Exit codes: 0 created (id echoed); 1 the request failed or the response
# carried no id; 2 usage.
azdo_create_markdown_item() {
  local type="${1-}" title="${2-}" area="${3-}" tags="${4-}" desc_file="${5-}"
  if [[ $# -lt 5 || -z "$type" || -z "$title" || -z "$area" || ! -r "$desc_file" ]]; then
    echo "usage: azdo_create_markdown_item <type> <title> <area> <tags> <description-file>" >&2
    return 2
  fi
  : "${AZURE_DEVOPS_EXT_PAT:?AZURE_DEVOPS_EXT_PAT must be set}"

  local url body_file out
  url="$(azdo_project_url_path)/_apis/wit/workitems/\$$(_azdo_urlquote "$type")?api-version=7.1"

  # Removed on both paths rather than with a `trap ... EXIT`: this file is
  # SOURCED, so a trap here would replace the calling script's own.
  body_file="$(mktemp)"
  python3 -c '
import json, sys
title, area, tags, path = sys.argv[1:5]
with open(path, encoding="utf-8") as fh:
    description = fh.read()
ops = [
    {"op": "add", "path": "/fields/System.Title", "value": title},
    {"op": "add", "path": "/fields/System.AreaPath", "value": area},
    {"op": "add", "path": "/fields/System.Description", "value": description},
    {"op": "add", "path": "/multilineFieldsFormat/System.Description", "value": "Markdown"},
]
if tags:
    ops.append({"op": "add", "path": "/fields/System.Tags", "value": tags})
print(json.dumps(ops))' "$title" "$area" "$tags" "$desc_file" > "$body_file" \
    || { rm -f "$body_file"; return 1; }

  local rc=0
  _azdo_post_new_item "$url" "$body_file" || rc=$?
  if [[ $rc -eq 65 ]]; then
    rc=0
    _azdo_retry_after_tag_heal azdo_create_markdown_item "$tags" \
      _azdo_post_new_item "$url" "$body_file" || rc=$?
  fi
  rm -f "$body_file"
  return "$rc"
}

# _azdo_post_new_item <url> <body-file>  POSTs one create patch and echoes the
# new id. Exit 0; 65 a tag in the patch has no usable definition (nothing was
# created, so the caller may resend the same file); 1 any other failure.
_azdo_post_new_item() {
  local url="$1" body_file="$2" out
  out=$(printf 'user = ":%s"\n' "$AZURE_DEVOPS_EXT_PAT" \
    | curl -sS -K - \
        -H 'Content-Type: application/json-patch+json' \
        -X POST "$url" --data-binary "@$body_file") || return 1

  printf '%s' "$out" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.stderr.write("azdo_create_markdown_item: unparseable response\n")
    sys.exit(1)
if "TagDefinitionNotFoundException" in (d.get("typeKey", ""), d.get("typeName", "").split(",")[0].split(".")[-1]):
    sys.stderr.write("azdo_create_markdown_item: a tag has no usable definition in the project\n")
    sys.exit(65)
if "id" not in d:
    sys.stderr.write("azdo_create_markdown_item: %s\n" % (d.get("message") or str(d)[:200]))
    sys.exit(1)
print(d["id"])'
}

# azdo_comment_markdown <id> <text-file>  posts a Markdown comment.
#
# `az boards work-item update --discussion` (what azdo_comment uses) writes
# System.History as HTML, so a Markdown comment needs the comments REST API with
# `?format=markdown`. Note the resource is spelled `workItems` on this route,
# unlike the lower-case `workitems` of the create above — both are the service's
# own spellings.
#
# The text comes from a file and the serialised body goes to curl as a file, for
# the reason spelled out on azdo_create_markdown_item: a migrated GitHub comment
# is as long and as non-ASCII as an issue body, and one argv entry cannot hold
# it.
#
# Exit codes: 0 posted; 1 the request failed or the response carried no id;
# 2 usage.
azdo_comment_markdown() {
  local id="${1-}" text_file="${2-}"
  if [[ $# -lt 2 || -z "$id" || ! -r "$text_file" ]]; then
    echo "usage: azdo_comment_markdown <id> <text-file>" >&2
    return 2
  fi
  : "${AZURE_DEVOPS_EXT_PAT:?AZURE_DEVOPS_EXT_PAT must be set}"

  local url body_file out
  url="$(azdo_project_url_path)/_apis/wit/workItems/${id}/comments?format=markdown&api-version=7.1-preview.4"

  body_file="$(mktemp)"
  python3 -c '
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    print(json.dumps({"text": fh.read()}))' "$text_file" > "$body_file" \
    || { rm -f "$body_file"; return 1; }

  out=$(printf 'user = ":%s"\n' "$AZURE_DEVOPS_EXT_PAT" \
    | curl -sS -K - \
        -H 'Content-Type: application/json' \
        -X POST "$url" --data-binary "@$body_file") || { rm -f "$body_file"; return 1; }
  rm -f "$body_file"

  printf '%s' "$out" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.stderr.write("azdo_comment_markdown: unparseable response\n")
    sys.exit(1)
if "id" not in d:
    sys.stderr.write("azdo_comment_markdown: %s\n" % (d.get("message") or str(d)[:200]))
    sys.exit(1)' >/dev/null
}

# azdo_closed_states  echoes "'Closed','Completed','Done'" — ready to interpolate
# into a WIQL `NOT IN (...)`.
#
# Read the states, never write them down. State NAMES are set by the project's
# process template and differ between them — a Basic project has Done, an
# Agile-derived one does not — while the CATEGORIES are template-independent.
# So key on the category: Completed and Removed are the ones that mean "not
# open". A fixed list is wrong somewhere, always.
azdo_closed_states() {
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  az devops invoke --org "$(azdo_org_url)" --area wit --resource workitemtypes \
    --route-parameters project="$AZDO_PROJECT" \
    --api-version 7.1 --output json --only-show-errors \
  | python3 -c '
import sys, json
d = json.load(sys.stdin)
closed = sorted({s["name"] for t in d.get("value", [])
                 for s in t.get("states", [])
                 if s.get("category") in ("Completed", "Removed")})
print(",".join("%s%s%s" % ("'"'"'", c, "'"'"'") for c in closed))'
}

# azdo_wiql <query>  echoes the matching work-item ids, one per line.
#
# Two things this exists to get right:
#
# 1. `az boards query` is unusable. It exits 0 and prints NOTHING AT ALL -- not
#    `[]`, zero bytes -- in every output format, reproduced against two
#    organizations and three projects, while the identical WIQL through
#    `az devops invoke` returns rows. Do not "simplify" this back to it.
# 2. A missing Area Path does not return zero rows, it ERRORS with TF51011.
#    That gets exit 2, because an empty result is also this command's
#    legitimate "nothing is open" answer and the caller must be able to tell
#    them apart.
#
# The body is built with python3 rather than string-interpolated: a WIQL query
# carries both single quotes and backslashes, and hand-quoting it into JSON is
# exactly where the escaping breaks.
azdo_wiql() {
  local query="${1:?azdo_wiql requires a WIQL query}" body out rc=0
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"

  body=$(python3 -c 'import json, sys; print(json.dumps({"query": sys.argv[1]}))' "$query")

  out=$(printf '%s' "$body" | az devops invoke \
          --org "$(azdo_org_url)" --area wit --resource wiql \
          --route-parameters project="$AZDO_PROJECT" \
          --http-method POST --in-file /dev/stdin --api-version 7.1 \
          --output json --only-show-errors 2>&1) || rc=$?

  if [[ "$rc" -ne 0 ]]; then
    if [[ "$out" == *TF51011* ]]; then
      printf '%s\n' "$out" >&2
      return 2
    fi
    printf '%s\n' "$out" >&2
    return 1
  fi

  printf '%s' "$out" | python3 -c '
import sys, json
for w in json.load(sys.stdin).get("workItems", []):
    print(w["id"])'
}

# azdo_work_item_types  echoes the project's work-item type names, one per line.
#
# What /new offers and what /triage orders by: Azure DevOps has no `bug` LABEL,
# it has a Bug TYPE, so "bugs first" keys off this rather than a tag. Shares the
# workitemtypes call with azdo_closed_states -- a caller needing both should
# capture them from one invocation rather than paying for two round trips.
azdo_work_item_types() {
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  az devops invoke --org "$(azdo_org_url)" --area wit --resource workitemtypes \
    --route-parameters project="$AZDO_PROJECT" \
    --api-version 7.1 --output json --only-show-errors \
  | python3 -c '
import sys, json
for t in json.load(sys.stdin).get("value", []):
    print(t["name"])'
}

# azdo_fields <ids-csv>  echoes one JSON object per work item, one per line,
# with keys: id, title, state, tags, iteration, rev.
#
# This second call is not optional. WIQL returns IDS ONLY -- the SELECTTed
# columns come back as a `columns[]` description of the fields, not their
# values -- so anything beyond the id needs workitemsbatch.
#
# System.Tags is ABSENT from the response when a work item has no tags: the key
# is missing, not null and not an empty string. Defaulted here so callers never
# have to remember.
#
# `rev` is the work item's revision number, taken from the batch response
# (top-level, not under `fields`), NOT defaulted -- `null` when absent, so a
# caller guarding a write can tell "no revision was read" from "revision 0"
# (#500). _azdo_edit_tags refuses to write rather than guess.
azdo_fields() {
  local ids="${1:?azdo_fields requires a comma-separated id list}"
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  [[ -n "${ids//,/}" ]] || return 0

  python3 -c '
import json, sys
print(json.dumps({"ids": [int(i) for i in sys.argv[1].split(",") if i.strip()],
                  "fields": ["System.Id", "System.Title", "System.State",
                             "System.Tags", "System.IterationPath"]}))' "$ids" \
  | az devops invoke --org "$(azdo_org_url)" --area wit --resource workitemsbatch \
      --route-parameters project="$AZDO_PROJECT" \
      --http-method POST --in-file /dev/stdin --api-version 7.1 \
      --output json --only-show-errors \
  | python3 -c '
import sys, json
for w in json.load(sys.stdin).get("value", []):
    f = w.get("fields", {})
    print(json.dumps({
        "id":        f.get("System.Id"),
        "title":     f.get("System.Title", ""),
        "state":     f.get("System.State", ""),
        "tags":      f.get("System.Tags", ""),
        "iteration": f.get("System.IterationPath", ""),
        "rev":       w.get("rev"),
    }))'
}

# _azdo_nodes <area|iteration>  shared by azdo_areas / azdo_iterations.
#
# Two traps, both silent. The response is a SINGLE OBJECT, not an array, so the
# obvious `--query '[].name'` returns nothing at all -- no output, no error,
# exit 0 -- which is indistinguishable from a project that has no nodes. And
# `children` is null rather than [] on a childless project, so `length(children)`
# ERRORS. Parsing in python rather than JMESPath sidesteps both.
#
# --depth is passed because it defaults to 1, which hides nested nodes -- the
# sprints that actually hold work items.
_azdo_nodes() {
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  az boards "$1" project list --org "$(azdo_org_url)" --project "$AZDO_PROJECT" \
    --depth 3 --output json --only-show-errors \
  | python3 -c '
import sys, json
for c in (json.load(sys.stdin).get("children") or []):
    print(c["name"])'
}

azdo_areas()      { _azdo_nodes area; }
azdo_iterations() { _azdo_nodes iteration; }

# azdo_iteration_dates  echoes every iteration, root included, parents before
# children, as `<System.IterationPath><TAB><YYYY-MM-DD>`. An iteration with no
# finish date gets `9999-12-31`, so the column sorts without a null case.
#
# Two reasons this is not azdo_iterations with a date column. It descends into
# `children` rather than listing the first level, because iterations NEST and
# the sprints that hold work items are the nested ones. And it converts the
# node's `path` into the form work items actually store: a node's path is
# `\MyProject\Iteration\Sprint 1`, while System.IterationPath is
# `MyProject\Sprint 1` -- so a path read straight off the listing matches no
# work item at all.
#
# The segment that goes is the one at index 1, dropped BY POSITION and never by
# name: it is the classification root's localized name, so matching the literal
# `Iteration` breaks on a non-English organization.
azdo_iteration_dates() {
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  az boards iteration project list --org "$(azdo_org_url)" --project "$AZDO_PROJECT" \
    --depth 3 --output json --only-show-errors \
  | python3 -c '
import sys, json

def walk(node):
    parts = [p for p in (node.get("path") or "").split("\\") if p]
    del parts[1:2]
    attrs = node.get("attributes") or {}
    finish = (attrs.get("finishDate") or "9999-12-31T00:00:00Z")[:10]
    print("\\".join(parts), finish, sep="\t")
    for child in (node.get("children") or []):
        walk(child)

walk(json.load(sys.stdin))'
}

# azdo_iteration_clause <path>  echoes the WIQL condition that scopes a query to
# <path>, led by a newline so it appends to a query line; nothing at all for an
# empty <path>, which is what makes an unscoped caller a no-op.
#
# The project root takes `=`, not `UNDER`: every work item in the project is
# UNDER the root, so `UNDER` there scopes to everything. The root is this
# forge's `backlog`, and `backlog` has to mean the items parked at the root.
#
# Single quotes in the path are doubled -- WIQL's own escape -- so an iteration
# named `Bob's` produces a query that still parses.
azdo_iteration_clause() {
  local path="${1:-}"
  [[ -n "$path" ]] || return 0
  local op=UNDER
  if [[ "$path" == "${AZDO_PROJECT:-}" ]]; then op='='; fi
  local quoted="${path//\'/\'\'}"
  printf "\n  AND [System.IterationPath] %s '%s'\n" "$op" "$quoted"
}

# azdo_active_pr_work_items  echoes the ids of work items linked to an ACTIVE
# pull request, one per line, sorted and deduplicated.
#
# "Not WIP" means no *active* PR: a completed or abandoned one does not count,
# which is why --status is `active` and not `all`. Note there is no `open` --
# the values are active / completed / abandoned / all.
#
# Iterates the active PRs (few) and asks each for its work items, rather than
# asking every work item for its PRs (many). Both --query paths here were
# verified against a live organization.
#
# Empty output is a legitimate answer meaning nothing is WIP, not a failure.
azdo_active_pr_work_items() {
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  : "${AZDO_REPO:?AZDO_REPO must be set — call resolve_azdo_context first}"
  local org_url pr
  org_url="$(azdo_org_url)"

  for pr in $(az repos pr list --org "$org_url" --project "$AZDO_PROJECT" \
                --repository "$AZDO_REPO" --status active \
                --output tsv --only-show-errors --query '[].pullRequestId'); do
    az repos pr work-item list --org "$org_url" --id "$pr" \
      --output tsv --only-show-errors --query '[].id'
  done | sort -u
}

# azdo_set_tags <work-item-id> <tags> [expected-rev]  REPLACES a work item's tags
# outright. <tags> is semicolon-delimited ("a;b"); an empty string clears them.
#
# With [expected-rev] (an integer) the PATCH leads with a json-patch `test` on
# /rev, so the server applies the replace only if the item is still at that
# revision. A stale one is rejected atomically with typeKey
# TestPatchOperationFailedException (live evidence: docs/ai-notes/
# 2026-10-08-azdo-writeback-live-run.md, Step 5, #488) and exits 64 with nothing
# echoed. Without it the body is the plain replace, as before.
#
# WARNING -- THE ID IS ORG-SCOPED, NOT PROJECT-SCOPED.
#
# OBSERVED (sandbox, 2026-10-08): the PATCH below goes to /_apis/wit/workitems/<id>,
# which carries NO project segment, and neither does `az boards work-item show
# --id`. AZDO_PROJECT does not constrain the write; it is used only by the reads.
# Ids are allocated per ORGANIZATION, and the id a plan predicts need not be the
# one the project holds -- a run that expected to create work item 5 got 6, and a
# read of 5 from this project errors TF401232 ("does not exist, or you do not
# have permissions to read it"), which does not distinguish the two cases.
#
# INFERRED from that URL shape, and deliberately NOT TESTED: that a PATCH naming
# an id belonging to a DIFFERENT project would be accepted and rewrite it. The
# experiment that would settle it is a write into a project we do not own, so we
# will not run it. Treat it as an unverified worst case.
#
# The instruction does not depend on which of those it is. Never pass an id you
# guessed, counted on, or carried over from a plan. Pass one you have READ BACK
# from the project you intend to touch, and verify its System.TeamProject first
# if anything is riding on it.
#
# This exists because `az boards work-item update --fields "System.Tags=..."`
# cannot do it. That form APPENDS -- successive calls accumulate -- and an empty
# value is a silent no-op, so an "unpark" verb cannot be built on it at all.
# Verified: alpha;beta;unparked stayed put on every --fields attempt, and was
# reduced to alpha and then cleared only through the json-patch below.
#
# It goes through curl rather than `az devops invoke` because the latter cannot
# send this media type: `--media-type application/json-patch+json` fails with an
# internal "'type'" traceback in azure-devops extension 1.0.4. Revisit if that
# is fixed upstream.
#
# The PAT is passed via a curl config on stdin (`-K -`), never on the command
# line, so it does not appear in `ps` output or a process listing.
#
# _azdo_patch_item <caller> <id> <json-patch-body>  PATCHes a work item.
#
# Shared by every write function so the json-patch `test`-on-/rev conflict
# mapping lives in exactly one place (#500). <caller> names the function in
# any error message, since this one is private and a caller-facing message
# naming it would be confusing.
#
# The body goes to curl as a FILE (`--data-binary @`), not an argument: a
# Markdown description runs to tens of kilobytes, and Linux caps a single argv
# entry at 128 KiB (see azdo_create_markdown_item).
#
# Exit 0 (response JSON on stdout); 64 revision conflict (the leading `test`
# op on /rev failed -- nothing was applied, nothing is echoed); 65 a tag in
# the body has no usable definition (TagDefinitionNotFoundException -- nothing
# was applied; only a tag write can get it, and those heal it); 1 any other
# failure (transport error, an unparseable response, or a response without
# `fields`).
#
# The library never retries: the caller decides (#500).
_azdo_patch_item() {
  local caller="${1-}" id="${2-}" body="${3-}"
  : "${AZURE_DEVOPS_EXT_PAT:?AZURE_DEVOPS_EXT_PAT must be set}"
  local url out body_file
  url="$(azdo_org_url)/_apis/wit/workitems/${id}?api-version=7.1"

  # Removed on both paths rather than with a `trap ... EXIT`: this file is
  # SOURCED, so a trap here would replace the calling script's own.
  body_file="$(mktemp)"
  printf '%s' "$body" > "$body_file"
  out=$(printf 'user = ":%s"\n' "$AZURE_DEVOPS_EXT_PAT" \
    | curl -sS -K - \
        -H 'Content-Type: application/json-patch+json' \
        -X PATCH "$url" --data-binary "@$body_file") || { rm -f "$body_file"; return 1; }
  rm -f "$body_file"
  printf '%s' "$out" | python3 -c '
import sys, json
caller = sys.argv[1]
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.stderr.write("%s: unparseable response\n" % caller)
    sys.exit(1)
if d.get("typeKey") == "TestPatchOperationFailedException":
    sys.stderr.write("%s: revision conflict: %s\n" % (caller, d.get("message", "")))
    sys.exit(64)
if "TagDefinitionNotFoundException" in (d.get("typeKey", ""), d.get("typeName", "").split(",")[0].split(".")[-1]):
    sys.stderr.write("%s: a tag has no usable definition in the project\n" % caller)
    sys.exit(65)
if "fields" not in d:
    sys.stderr.write("%s: unexpected response: %s\n" % (caller, str(d)[:200]))
    sys.exit(1)
print(json.dumps(d))' "$caller"
}

# --- tag definitions -------------------------------------------------------
#
# A work-item write that names a tag can fail with TagDefinitionNotFoundException
# while nothing else is wrong: the identity HAS the Tagging "Create" permission,
# and a never-seen name IS created implicitly by the same PATCH. The failing
# names answered with the GUID of a definition the Tagging API reports as gone,
# so the name resolved to a stale definition; an explicit create through the
# Tagging API fixed it, and the write then went through. The state did not
# reproduce later. See docs/ai-notes/2026-12-22-azdo-tag-definition-missing.md.

# _azdo_project_id  echoes the project's GUID. The Tagging API scopes by it --
# the project NAME in that position is a 400 (live, 2026-12-22).
_azdo_project_id() {
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  : "${AZURE_DEVOPS_EXT_PAT:?AZURE_DEVOPS_EXT_PAT must be set}"
  local out
  out=$(printf 'user = ":%s"\n' "$AZURE_DEVOPS_EXT_PAT" \
    | curl -sS -K - \
        "$(azdo_org_url)/_apis/projects/$(_azdo_urlquote "$AZDO_PROJECT")?api-version=7.1") || return 1
  printf '%s' "$out" | python3 -c '
import sys, json, re
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.stderr.write("azdo_ensure_tag: unparseable project response\n")
    sys.exit(1)
pid = str(d.get("id", ""))
if not re.fullmatch(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", pid):
    sys.stderr.write("azdo_ensure_tag: could not read the project id: %s\n" % (d.get("message") or str(d)[:200]))
    sys.exit(1)
print(pid)'
}

# _azdo_create_tag_definition <project-id> <tag>  POSTs one definition. Exit 0
# created OR already there (VS403180; names compare case-insensitively); 1 else.
_azdo_create_tag_definition() {
  local pid="$1" tag="$2" body_file out
  body_file="$(mktemp)"
  python3 -c 'import json, sys; print(json.dumps({"name": sys.argv[1]}))' "$tag" > "$body_file"
  out=$(printf 'user = ":%s"\n' "$AZURE_DEVOPS_EXT_PAT" \
    | curl -sS -K - \
        -H 'Content-Type: application/json' \
        -X POST "$(azdo_org_url)/_apis/tagging/scopes/${pid}/tags?api-version=7.1-preview.1" \
        --data-binary "@$body_file") || { rm -f "$body_file"; return 1; }
  rm -f "$body_file"
  printf '%s' "$out" | python3 -c '
import sys, json
tag = sys.argv[1]
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.stderr.write("azdo_ensure_tag: unparseable response for %s\n" % tag)
    sys.exit(1)
if d.get("id") and d.get("name"):
    sys.exit(0)
if d.get("typeKey") == "TagOperationFailed" and "VS403180" in d.get("message", ""):
    sys.exit(0)
sys.stderr.write("azdo_ensure_tag: could not create %s: %s\n" % (tag, d.get("message") or str(d)[:200]))
sys.exit(1)' "$tag"
}

# azdo_ensure_tag <tag>...  makes sure the project has a definition for every
# <tag>, resolving the project once. Stops at the first tag that fails.
# Exit 0 each created or already present; 1 the project or a create failed;
# 2 usage (no tag, or an empty one).
azdo_ensure_tag() {
  local tag pid
  if [[ $# -eq 0 ]]; then
    echo "usage: azdo_ensure_tag <tag>..." >&2
    return 2
  fi
  for tag in "$@"; do
    if [[ -z "$tag" ]]; then
      echo "usage: azdo_ensure_tag <tag>... (empty tag)" >&2
      return 2
    fi
  done
  pid="$(_azdo_project_id)" || return 1
  for tag in "$@"; do
    _azdo_create_tag_definition "$pid" "$tag" || return 1
  done
}

# _azdo_ensure_tags <tags>  ensures every tag of a semicolon-delimited set. The
# write error names a GUID, not the tag, so the whole set is ensured; one
# already present costs a 409 and nothing else.
_azdo_ensure_tags() {
  local list=() tag
  while IFS= read -r tag; do
    list+=("$tag")
  done < <(python3 -c '
import sys
for t in sys.argv[1].split(";"):
    if t.strip():
        print(t.strip())' "$1")
  [[ ${#list[@]} -gt 0 ]] || return 0
  azdo_ensure_tag "${list[@]}"
}

# _azdo_retry_after_tag_heal <caller> <tags> <command...>  runs after <command>
# exited 65: ensures every tag in <tags>, then runs <command> ONCE more and
# passes its output and status through. A second 65 is exit 1 with the manual
# fix spelled out -- never a loop.
_azdo_retry_after_tag_heal() {
  local caller="$1" tags="$2" rc=0
  shift 2
  if ! _azdo_ensure_tags "$tags"; then
    echo "$caller: could not create a missing tag definition for '$tags'" >&2
    return 1
  fi
  "$@" || rc=$?
  if [[ $rc -eq 65 ]]; then
    echo "$caller: a tag in '$tags' still has no usable definition after creating it — add the tag once by hand in the web UI, then retry" >&2
    return 1
  fi
  return "$rc"
}

# Exit codes: 0 replaced (tags echoed); 1 the request failed; 2 usage (including
# a non-integer expected-rev, rejected before any request); 64 revision conflict.
azdo_set_tags() {
  local id="${1:?azdo_set_tags requires a work-item id}"
  local tags="${2?azdo_set_tags requires a tag string (empty clears)}"
  local rev="${3-}"
  : "${AZURE_DEVOPS_EXT_PAT:?AZURE_DEVOPS_EXT_PAT must be set}"
  if [[ -n "$rev" && ! "$rev" =~ ^[0-9]+$ ]]; then
    echo "azdo_set_tags: expected revision must be an integer, got '$rev'" >&2
    return 2
  fi
  local body
  body=$(python3 -c '
import json, sys
ops = [{"op": "replace", "path": "/fields/System.Tags", "value": sys.argv[1]}]
if sys.argv[2]:
    ops.insert(0, {"op": "test", "path": "/rev", "value": int(sys.argv[2])})
print(json.dumps(ops))' "$tags" "$rev")

  local resp rc=0
  resp=$(_azdo_patch_item azdo_set_tags "$id" "$body") || rc=$?
  if [[ $rc -eq 65 ]]; then
    rc=0
    resp=$(_azdo_retry_after_tag_heal azdo_set_tags "$tags" \
             _azdo_patch_item azdo_set_tags "$id" "$body") || rc=$?
  fi
  [[ $rc -eq 0 ]] || return "$rc"
  printf '%s' "$resp" | python3 -c '
import sys, json
d = json.load(sys.stdin)
tags = d["fields"].get("System.Tags", "")
if not isinstance(tags, str):
    # Printed as a repr it would read to a caller as "no such tag".
    sys.stderr.write("azdo_set_tags: System.Tags in the response is not text\n")
    sys.exit(1)
print(tags)'
}

# azdo_html_escape  filter: stdin to stdout, escaping & < > " for System.Description.
#
# System.Description is an HTML field (type=html, verified live 2026-10-08), so
# anything interpolated into it -- an AC line, a file path -- must be escaped or
# it breaks the stored markup. html.escape is standard library; no dependency.
azdo_html_escape() {
  python3 -c 'import html, sys; sys.stdout.write(html.escape(sys.stdin.read()))'
}

# azdo_description <id>  echoes the work item's current System.Description.
#
# Exit 0 on success INCLUDING an absent field, which echoes nothing: a work item
# that has never had a description simply omits the key. Exit 1 on a read error.
# Callers must capture the status -- an empty echo alone cannot tell the two
# apart, and composing a write from a failed read destroys the existing body.
#
# Exit 1 also when the response has no `fields` object, matching the other
# parsers: read as an empty description it would make azdo_set_description pick
# `add`, which APPENDS to the existing body rather than replacing it.
azdo_description() {
  local id="${1:?azdo_description requires a work-item id}"
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  az boards work-item show --id "$id" --org "$(azdo_org_url)" \
      --output json --only-show-errors \
  | python3 -c '
import sys, json
d = json.load(sys.stdin)
if "fields" not in d:
    sys.stderr.write("azdo_description: unexpected response: %s\n" % str(d)[:200])
    sys.exit(1)
sys.stdout.write(d["fields"].get("System.Description", ""))'
}

# azdo_description_row <id>  echoes {"rev": N, "description": "..."} -- ONE
# read returning both, so a caller composing a body from the current
# description can guard its write with the same revision it read (#500), the
# way azdo_set_description and azdo_set_markdown_description do internally.
# Public so a command doc doesn't have to reach past an underscore-prefixed
# name to get (description, rev) together. Deliberately a separate
# `az boards work-item show` call rather than reusing azdo_description, which
# #498 edits independently -- duplicated for now, foldable once that lands.
#
# Exit 0; 1 on a read failure or a response without `fields` or an integer
# `rev` -- the write must never fall back to an unguarded one.
azdo_description_row() {
  local id="${1:?azdo_description_row requires a work-item id}"
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  az boards work-item show --id "$id" --org "$(azdo_org_url)" \
      --output json --only-show-errors \
  | python3 -c '
import sys, json
d = json.load(sys.stdin)
rev = d.get("rev")
if "fields" not in d or not isinstance(rev, int) or isinstance(rev, bool):
    sys.stderr.write("azdo_description_row: unexpected response shape\n")
    sys.exit(1)
print(json.dumps({"rev": rev,
                  "description": d["fields"].get("System.Description", "")}))'
}

# azdo_set_description <id> <html> [expected-rev]  writes System.Description,
# echoes it back.
#
# WARNING -- the id is ORG-SCOPED. This PATCH goes to the same project-less URL
# as azdo_set_tags, so the note above that function applies here in full --
# including which part of it is observed and which part is only inferred. Pass
# an id read back from the project you mean to touch.
#
# The json-patch op is CHOSEN FROM THE READ, never fixed. `add` on an existing
# field is the appending behaviour azdo_set_tags exists to escape, so the read is
# load-bearing in that direction. In the other direction it is belt-and-braces:
# `replace` on a field that does NOT exist yet was observed to SUCCEED (absent
# System.Tags, sandbox 2026-10-08), so the once-stated claim that it errors is
# wrong -- at least for System.Tags; System.Description was never sent that way
# because this function correctly chose `add`. Keep choosing from the read
# anyway: `add`-on-absent is the behaviour we rely on, not the behaviour we
# happened to observe once, and the caller has to read to compose the new body
# regardless. See docs/ai-notes/2026-10-08-azdo-writeback-live-run.md.
#
# A second write REPLACES rather than appends -- verified live, same run; the
# whole write path rests on it. The service does rewrite the stored markup
# (`<p>x</p>` comes back `<p>x </p>`), so never compare a round trip with `==`.
#
# The write is guarded by a json-patch `test` on /rev (#500), taken from the
# same read that chooses `add` vs `replace` unless [expected-rev] overrides it
# -- the override is what lets a caller cover a read-compose-write window wider
# than this function's own read (e.g. /enrich composing the body in between).
# Live evidence that the op works and is atomic -- a stale rev is rejected and
# the replace does NOT apply: docs/ai-notes/2026-10-08-azdo-writeback-live-run.md,
# Step 5.
#
# Exit 0 success, 1 read or write failure (including a read without an integer
# rev), 2 usage, 64 revision conflict (never retried; the caller decides).
azdo_set_description() {
  local id="${1-}" html="${2-}" rev="${3-}"
  if [[ -z "$id" || $# -lt 2 ]]; then
    echo "usage: azdo_set_description <id> <html> [expected-rev]" >&2
    return 2
  fi
  if [[ -n "$rev" && ! "$rev" =~ ^[0-9]+$ ]]; then
    echo "azdo_set_description: expected revision must be an integer, got '$rev'" >&2
    return 2
  fi
  : "${AZURE_DEVOPS_EXT_PAT:?AZURE_DEVOPS_EXT_PAT must be set}"

  local row rc=0
  row="$(azdo_description_row "$id")" || rc=$?
  if [[ $rc -ne 0 || -z "$row" ]]; then
    echo "azdo_set_description: could not read work item $id — refusing to write" >&2
    return 1
  fi

  local current read_rev
  current=$(printf '%s' "$row" | python3 -c 'import sys,json; sys.stdout.write(json.load(sys.stdin)["description"])')
  read_rev=$(printf '%s' "$row" | python3 -c 'import sys,json; print(json.load(sys.stdin)["rev"])')
  [[ -n "$rev" ]] || rev="$read_rev"

  local op=add
  [[ -n "$current" ]] && op=replace

  local body
  body=$(python3 -c '
import json, sys
print(json.dumps([{"op": "test", "path": "/rev", "value": int(sys.argv[3])},
                  {"op": sys.argv[1], "path": "/fields/System.Description",
                   "value": sys.argv[2]}]))' "$op" "$html" "$rev")

  local resp
  resp=$(_azdo_patch_item azdo_set_description "$id" "$body") || return $?
  printf '%s' "$resp" | python3 -c '
import sys, json
d = json.load(sys.stdin)
sys.stdout.write(d["fields"].get("System.Description", ""))'
}

# azdo_description_format <id>  echoes `markdown` or `html` (#683).
#
# A board carries both. Items created before #642 are HTML; anything created or
# migrated since is Markdown. Writing the wrong one is not cosmetic: HTML stored
# in a Markdown item is kept as raw text, and a later patch cannot put the format
# back without also resending a value ("The type changed without a value").
#
# `az boards work-item show` does not carry the format, so this reads the REST
# resource itself. The key is multilineFieldsFormat["System.Description"]; an
# ABSENT key is how the service spells HTML. The value has been observed as both
# `markdown` and `Markdown`, so the comparison is case-insensitive and the echo
# is always lower case.
#
# Unlike the PATCH writers this URL is PROJECT-scoped, so the project name is
# percent-encoded through azdo_project_url_path -- a project name may hold a
# space, which would otherwise split into a second curl argument.
#
# Exit 0 with the format echoed; 1 on a read failure or a response without
# `fields`, echoing NOTHING. A caller must never read silence as `html`: that is
# exactly how HTML gets written into a Markdown item. 2 usage.
azdo_description_format() {
  local id="${1-}"
  if [[ -z "$id" ]]; then
    echo "usage: azdo_description_format <id>" >&2
    return 2
  fi
  : "${AZURE_DEVOPS_EXT_PAT:?AZURE_DEVOPS_EXT_PAT must be set}"

  local url out
  url="$(azdo_project_url_path)/_apis/wit/workitems/${id}?api-version=7.1"

  out=$(printf 'user = ":%s"\n' "$AZURE_DEVOPS_EXT_PAT" \
    | curl -sS -K - "$url") || return 1

  printf '%s' "$out" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.stderr.write("azdo_description_format: unparseable response\n")
    sys.exit(1)
if "fields" not in d:
    sys.stderr.write("azdo_description_format: unexpected response: %s\n" % str(d)[:200])
    sys.exit(1)
fmt = (d.get("multilineFieldsFormat") or {}).get("System.Description") or "html"
print(str(fmt).lower())'
}

# azdo_set_markdown_description <id> <body-file> [expected-rev]  writes
# System.Description as Markdown and echoes the stored value back (#683).
#
# The counterpart of azdo_set_description for an item whose description format
# is `markdown` -- ask azdo_description_format first, never guess. The body is
# stored verbatim: no HTML escaping, headings and fenced code intact.
#
# The format op rides in the SAME patch as the value, as it does on the create
# in azdo_create_markdown_item. The format is a property of the item, and the
# service rejects a format change sent on its own.
#
# The body is read from a FILE inside python and the serialised patch is
# captured into a shell variable, never passed as a python argv entry -- for
# the reason spelled out on azdo_create_markdown_item: an enriched body runs to
# tens of kilobytes and one argv entry cannot hold it. _azdo_patch_item in turn
# writes that variable to a file before handing it to curl, so the same limit
# is never hit on that side either.
#
# The op is chosen from a read, exactly as azdo_set_description chooses it, and
# a failed read refuses the write -- composing from an empty read would pick
# `add`, which appends to the body it meant to replace. The write is guarded by
# a json-patch `test` on /rev (#500), taken from that same read unless
# [expected-rev] overrides it -- the override is what lets a caller cover a
# read-compose-write window wider than this function's own read, exactly as it
# does for azdo_set_description. The PATCH URL is the same org-scoped one
# azdo_set_description uses, so the warning on that function about passing an
# id read back from the project you mean to touch applies here in full.
#
# Exit 0 success, 1 read or write failure, 2 usage, 64 revision conflict
# (never retried; the caller decides).
azdo_set_markdown_description() {
  local id="${1-}" body_file="${2-}" rev="${3-}"
  if [[ $# -lt 2 || -z "$id" || ! -r "$body_file" ]]; then
    echo "usage: azdo_set_markdown_description <id> <body-file> [expected-rev]" >&2
    return 2
  fi
  if [[ -n "$rev" && ! "$rev" =~ ^[0-9]+$ ]]; then
    echo "azdo_set_markdown_description: expected revision must be an integer, got '$rev'" >&2
    return 2
  fi
  : "${AZURE_DEVOPS_EXT_PAT:?AZURE_DEVOPS_EXT_PAT must be set}"

  local row rc=0
  row="$(azdo_description_row "$id")" || rc=$?
  if [[ $rc -ne 0 || -z "$row" ]]; then
    echo "azdo_set_markdown_description: could not read work item $id — refusing to write" >&2
    return 1
  fi

  local current read_rev
  current=$(printf '%s' "$row" | python3 -c 'import sys,json; sys.stdout.write(json.load(sys.stdin)["description"])')
  read_rev=$(printf '%s' "$row" | python3 -c 'import sys,json; print(json.load(sys.stdin)["rev"])')
  [[ -n "$rev" ]] || rev="$read_rev"

  local op=add
  [[ -n "$current" ]] && op=replace

  local body
  body=$(python3 -c '
import json, sys
op, rev, path = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, encoding="utf-8") as fh:
    description = fh.read()
print(json.dumps([
    {"op": "test", "path": "/rev", "value": int(rev)},
    {"op": op, "path": "/fields/System.Description", "value": description},
    {"op": "add", "path": "/multilineFieldsFormat/System.Description", "value": "Markdown"},
]))' "$op" "$rev" "$body_file") || return 1

  local resp
  resp=$(_azdo_patch_item azdo_set_markdown_description "$id" "$body") || return $?
  printf '%s' "$resp" | python3 -c '
import sys, json
d = json.load(sys.stdin)
sys.stdout.write(d["fields"].get("System.Description", ""))'
}

# azdo_comment <id> <text>  posts a comment to the work item's discussion.
#
# `az boards work-item update --discussion` writes System.History, so no raw API
# call is needed for the write. Exit 0 success, 1 failure, 2 usage.
azdo_comment() {
  local id="${1-}" text="${2-}"
  if [[ -z "$id" || $# -lt 2 ]]; then
    echo "usage: azdo_comment <id> <text>" >&2
    return 2
  fi
  az boards work-item update --id "$id" --org "$(azdo_org_url)" \
    --discussion "$text" --output json --only-show-errors >/dev/null
}

# azdo_comments <id>  echoes one comment per line, oldest first, HTML STRIPPED.
#
# The comments API returns each body as HTML -- "<div>Enrichment lock acquired
# at ...</div>" -- so a caller matching a plain-text lock line finds nothing
# unless the tags come off first. Newlines inside a comment are collapsed so one
# comment stays one line and the caller's `tail -1` means what it looks like.
# Comments are sorted by id ascending: the same-second lock tie-breaker is lowest
# comment id, so a deterministic order makes `tail -1` mean "newest" reliably.
azdo_comments() {
  local id="${1:?azdo_comments requires a work-item id}"
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"
  az devops invoke --org "$(azdo_org_url)" --area wit --resource comments \
      --route-parameters project="$AZDO_PROJECT" workItemId="$id" \
      --api-version 7.1-preview --output json --only-show-errors \
  | python3 -c '
import sys, json, re, html
d = json.load(sys.stdin)
comments = sorted(d.get("comments", []), key=lambda x: x.get("id", 0))
for c in comments:
    text = re.sub(r"<[^>]+>", "", c.get("text", ""))
    print(" ".join(html.unescape(text).split()))'
}

# _azdo_edit_tags <id> <add|remove> <tag> [expected-rev]  shared read-modify-write.
#
# azdo_set_tags replaces the WHOLE string, so a single-tag edit has to read the
# current set first. The read's status is captured and a non-zero one aborts:
# azdo_fields defaults an absent System.Tags to "", so an empty read is
# indistinguishable from a failed one, and writing anyway would clear every tag
# the item has -- parked and roadmap included.
#
# The transform's status is checked explicitly: callers invoke with `||`, which
# suppresses errexit here, and an empty `next` would clear every tag.
#
# The guard is DEFAULT-ON (#500): without [expected-rev] the rev comes from this
# same read, so a plain caller is covered too, not just one that remembered to
# pass one. An explicit [expected-rev] wins over the read, which is what lets a
# caller cover a read-compose-write window wider than this function's own read
# (e.g. /enrich composing a description between reading it and writing it). A
# read whose rev is missing or not an integer refuses the write (exit 1, no
# PATCH) rather than falling back to an unguarded one.
_azdo_edit_tags() {
  local id="${1-}" mode="${2-}" tag="${3-}" rev="${4-}"
  if [[ -z "$id" || -z "$mode" || -z "$tag" ]]; then
    echo "usage: azdo_add_tag <id> <tag> | azdo_remove_tag <id> <tag> [expected-rev]" >&2
    return 2
  fi

  local row rc=0
  row="$(azdo_fields "$id")" || rc=$?
  if [[ $rc -ne 0 || -z "$row" ]]; then
    echo "_azdo_edit_tags: could not read work item $id — refusing to write" >&2
    return 1
  fi

  local parsed next read_rev
  parsed=$(printf '%s' "$row" | python3 -c '
import sys, json
row = json.loads(sys.stdin.readline())
mode, tag = sys.argv[1], sys.argv[2]
tags = [t.strip() for t in row.get("tags", "").split(";") if t.strip()]
if mode == "add":
    if tag not in tags:
        tags.append(tag)
else:
    tags = [t for t in tags if t.lower() != tag.lower()]
rev = row.get("rev")
print(json.dumps({
    "rev": rev if isinstance(rev, int) and not isinstance(rev, bool) else None,
    "tags": "; ".join(tags),
}))' "$mode" "$tag") || {
    echo "_azdo_edit_tags: could not compute the new tag set for work item $id — refusing to write" >&2
    return 1
  }
  # A single JSON object on one line, not two positional lines: a tag value
  # containing a newline (a server-side oddity, but observed) would otherwise
  # push part of the tag set onto a third line and silently drop it.
  read_rev=$(printf '%s' "$parsed" | python3 -c 'import sys,json; r=json.load(sys.stdin)["rev"]; print(r if r is not None else "")') || {
    echo "_azdo_edit_tags: could not read the revision for work item $id — refusing to write" >&2
    return 1
  }
  next=$(printf '%s' "$parsed" | python3 -c 'import sys,json; print(json.load(sys.stdin)["tags"])') || {
    echo "_azdo_edit_tags: could not read the new tag set for work item $id — refusing to write" >&2
    return 1
  }

  if [[ -z "$rev" ]]; then
    if [[ ! "$read_rev" =~ ^[0-9]+$ ]]; then
      echo "_azdo_edit_tags: work item $id was read without a revision — refusing to write" >&2
      return 1
    fi
    rev="$read_rev"
  fi

  azdo_set_tags "$id" "$next" "$rev"
}

# azdo_add_tag <id> <tag> [expected-rev]  adds one tag, preserving the rest;
# guarded by the rev it read unless [expected-rev] is given (exit 64 if stale).
azdo_add_tag() { _azdo_edit_tags "${1-}" add "${2-}" "${3-}"; }

# azdo_remove_tag <id> <tag> [expected-rev]  removes one tag, preserving the rest;
# guarded by the rev it read unless [expected-rev] is given (exit 64 if stale).
azdo_remove_tag() { _azdo_edit_tags "${1-}" remove "${2-}" "${3-}"; }

# azdo_latest_rev <id>  echoes the highest revision number of the work item.
# Exit 0; 1 if the revisions could not be read or none exist.
azdo_latest_rev() {
  local id="${1:?azdo_latest_rev requires a work-item id}" revs
  revs=$(_azdo_revisions "$id" azdo_latest_rev) || return 1
  printf '%s' "$revs" | _azdo_revision_scan latest ""
}

# azdo_tag_adder <id> <tag>  echoes the uniqueName of the identity on the MOST
# RECENT revision that added <tag> -- its System.Tags contains the tag while the
# previous revision's did not (the first revision counts if it already has it).
#
# Who ADDED a tag is not who last edited the item: a later edit by someone else
# keeps the tag but did not add it, and a tag removed and re-added belongs to the
# re-adder. Tags are split on `;`, trimmed and compared case-insensitively, as
# Azure DevOps treats them. System.ChangedBy is an identity object; a plain
# string is accepted only in the `Name <mail>` form (the mail is returned) --
# without a <mail> part there is no identity to return, so the tag counts as not
# found (64) rather than yielding a display name a caller might trust.
#
# Exit 0 found; 64 the tag is in no revision (or the adding revision names no
# identity); 1 a read failed; 2 usage.
azdo_tag_adder() {
  local id="${1-}" tag="${2-}"
  if [[ -z "$id" || -z "$tag" ]]; then
    echo "usage: azdo_tag_adder <id> <tag>" >&2
    return 2
  fi
  local revs
  revs=$(_azdo_revisions "$id" azdo_tag_adder) || return 1
  printf '%s' "$revs" | _azdo_revision_scan adder "$tag"
}

# azdo_editors_since_tag <id> <tag>  echoes the unique identities (uniqueNames,
# one per line, first spelling kept, compared case-insensitively) of every
# revision STRICTLY AFTER the one azdo_tag_adder would name -- any field change
# or comment counts. Empty output means nobody touched the item since.
#
# A later revision whose identity cannot be read fails (1) rather than being
# skipped: a caller vetting editors must not miss one it cannot name.
#
# Exit 0 success (including no later editor); 64 the tag is in no revision;
# 1 a read failed or a later revision names no identity; 2 usage.
azdo_editors_since_tag() {
  local id="${1-}" tag="${2-}"
  if [[ -z "$id" || -z "$tag" ]]; then
    echo "usage: azdo_editors_since_tag <id> <tag>" >&2
    return 2
  fi
  local revs
  revs=$(_azdo_revisions "$id" azdo_editors_since_tag) || return 1
  printf '%s' "$revs" | _azdo_revision_scan editors "$tag"
}

# _azdo_revisions <id> <caller>  echoes every revision of the work item, one
# JSON array (one page) per line.
#
# The revisions list is PAGED, oldest first, and `az devops invoke` does not
# follow continuation. A truncated page would drop the NEWEST revisions and so
# could return a stale adder or miss a later editor -- wrong for a security
# gate -- hence the explicit $top/$skip loop: pages are read until one returns
# fewer than the page size. Any page failing aborts with 1. Each read is
# captured before parsing so its failure is not masked by python receiving empty
# input.
_azdo_revisions() {
  local id="$1" caller="$2"
  : "${AZDO_PROJECT:?AZDO_PROJECT must be set — call resolve_azdo_context first}"

  local page_size=200 skip=0 out rc count revs="" page
  while :; do
    rc=0
    out=$(az devops invoke --org "$(azdo_org_url)" --area wit --resource revisions \
            --route-parameters project="$AZDO_PROJECT" id="$id" \
            --query-parameters "\$top=$page_size" "\$skip=$skip" \
            --api-version 7.1 --output json --only-show-errors) || rc=$?
    if [[ $rc -ne 0 || -z "$out" ]]; then
      echo "$caller: could not read revisions of work item $id" >&2
      return 1
    fi
    page=$(printf '%s' "$out" | python3 -c '
import sys, json
try:
    v = json.load(sys.stdin).get("value", [])
except ValueError:
    sys.stderr.write(sys.argv[1] + ": unparseable revisions response\n")
    sys.exit(1)
print(len(v))
print(json.dumps(v))' "$caller") || return 1
    count="${page%%$'\n'*}"
    revs+="${page#*$'\n'}"$'\n'
    [[ "$count" -ge "$page_size" ]] || break
    skip=$((skip + page_size))
  done
  printf '%s' "$revs"
}

# _azdo_revision_scan <adder|editors|latest> <tag>  reads _azdo_revisions output on
# stdin. Both modes share ONE definition of "the revision that added the tag"
# and of how an identity is read, so the two public functions cannot drift.
_azdo_revision_scan() {
  python3 -c '
import sys, json, re
mode, want = sys.argv[1], sys.argv[2].strip().lower()
revs = [r for line in sys.stdin if line.strip() for r in json.loads(line)]
revs.sort(key=lambda r: r.get("rev", 0))

if mode == "latest":
    if not revs:
        sys.stderr.write("azdo_latest_rev: work item has no revisions\n")
        sys.exit(1)
    print(revs[-1].get("rev", 0))
    sys.exit(0)

def tags(rev):
    raw = rev.get("fields", {}).get("System.Tags", "")
    return {t.strip().lower() for t in raw.split(";") if t.strip()}

def identity(rev):
    who = rev.get("fields", {}).get("System.ChangedBy", "")
    if isinstance(who, dict):
        return who.get("uniqueName", "")
    m = re.search(r"<([^<>]+)>\s*$", who)
    return m.group(1) if m else ""

added_at, had = None, False
for i, rev in enumerate(revs):
    has = want in tags(rev)
    if has and not had:
        added_at = i
    had = has
if added_at is None:
    sys.exit(64)

if mode == "adder":
    adder = identity(revs[added_at])
    if not adder:
        sys.exit(64)
    print(adder)
    sys.exit(0)

seen = []
for rev in revs[added_at + 1:]:
    who = identity(rev)
    if not who:
        sys.stderr.write("azdo_editors_since_tag: revision %s names no identity\n" % rev.get("rev", "?"))
        sys.exit(1)
    if who.lower() not in (s.lower() for s in seen):
        seen.append(who)
for who in seen:
    print(who)' "$1" "$2"
}
