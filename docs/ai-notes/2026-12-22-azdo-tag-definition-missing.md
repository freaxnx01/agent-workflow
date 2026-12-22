# Azure DevOps: TagDefinitionNotFoundException on a tag write (live, 2026-12-17 and 2026-12-22)

Observed in a consumer project on dev.azure.com while onboarding it. Org,
project, identities and ids are replaced by placeholders here.

## What failed

- `azdo_add_tag <id> enrichment-ongoing` (2026-12-17) and
  `azdo_add_tag <id> ai-implement` (2026-12-22) failed. `az boards work-item
  update --fields System.Tags=…` failed the same way. The response, as far as it
  was captured (it was truncated after `typeName`):

  ```json
  {"$id": "1", "innerException": null, "message": "<guid>",
   "typeName": "Microsoft.Azure.Devops.Tags.Server.TagDefinitionNotFoundException, Microsoft.Azure.Devops.Tags.Serv…"}
  ```

  `tests/fixtures/azdo-tag-definition-missing.json` is reconstructed from this;
  its `typeKey` follows the service's pattern (the short type name) and was not
  seen. The detector therefore accepts either `typeKey` or the `typeName` class.
- Nothing was applied: the work item's revision and tags were unchanged.

## What it was not

- **Not a permission.** The PAT's identity had Tagging `Create` (namespace
  `bb50f182-8e5e-40b8-bc21-e8752a1e7ae2`, bit 2) on the project token.
- **Not implicit creation in general.** A PATCH naming a never-seen tag
  created its definition implicitly and succeeded — twice, including right
  after that definition was deleted again.

## What fixed it

`POST https://dev.azure.com/<org>/_apis/tagging/scopes/<project-guid>/tags?api-version=7.1-preview.1`
with `{"name": "ai-implement"}` → 201, and the write then succeeded with the
same PAT.

- The `<guid>` in the failure message was not that new definition: a GET of it
  answered `TagNotFoundException` (404). The name resolved to a definition that
  no longer exists — the most likely cause, not a proven one.
- The scope must be the project **GUID**; the project name there is a 400.
- Names compare case-insensitively: posting `AI-Implement` for an existing
  `ai-implement` is a 409, `VS403180: The tag name '…' already exists.`

## Did not reproduce

After that explicit create, a PATCH adding `enrichment-ongoing` (which had
failed on 2026-12-17) succeeded implicitly. Why the state cleared is unknown.

## Consequence for the library

`scripts/lib/azdo.sh` heals the failure instead of predicting it:
`_azdo_patch_item` / `_azdo_post_new_item` exit 65, the tag writers then ensure
every tag in the set (the error names a GUID, not the tag) and resend the
identical body once. A second 65 stops with the manual fix. `ensure-azdo-tags.sh`
defines the workflow tags up front, which also covers a human tagging by hand.
