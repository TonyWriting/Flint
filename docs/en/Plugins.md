# Plugins

Flint comes with general capabilities: reading and writing local files, calling Azure Resource Manager, and running kubectl with read-only queries of standard Kubernetes resources allowed automatically. A specific platform also has its own custom resources (CRDs), operating procedures and documentation; these come in through **plugins**.

A plugin is a **data-only folder**: Flint never runs anything in it. It gives Flint three things:

1. **Read-only rules**: which queries of the platform's resources can run automatically;
2. **Guarded resources**: which resources are reconciled by a controller and must be changed with a stricter `patch` format;
3. **Knowledge**: an operating guide that helps the model understand the platform and know how to query it.

Plugins live under `Plugins/` in the team's [setup folder](Setup.md#setup-folder) and are maintained in the team's own repository. `-Setup` installs them to the Git-ignored `plugins/` in the Flint directory, so the Flint repository itself contains nothing platform-specific. `plugins/` is write-protected: the model's file tools cannot modify installed plugins, so the model cannot rewrite its own rules.

## Plugin layout

```
example/
  plugin.json                 manifest (required)
  guide.md                    operating guide (required)
  permissions/kubectl.json    read-only rules (optional)
```

```json
{
  "schema_version": 1,
  "name": "example",
  "version": "1.0.0",
  "summary": "Widgets platform: widgets are reconciled by the example controller.",
  "guide": "guide.md",
  "kubectl": {
    "rules": "permissions/kubectl.json",
    "guarded_patch_resources": ["widgets.example.io", "widgets"]
  }
}
```

| Field | Meaning |
|---|---|
| `schema_version` | Manifest format version, currently `1`. Flint rejects versions it does not know. |
| `name` | 2 to 32 lowercase letters, digits or hyphens, starting with a letter. It sets the install directory `plugins/<name>/`, and the plugin's folder name in the setup folder must match it (case-insensitive). |
| `version` | In `MAJOR.MINOR.PATCH` format, shown at startup and in `/status`; raise it whenever the plugin's content changes. |
| `summary` | One line of 1 to 400 characters that tells the model which domain the plugin covers. |
| `guide` | Relative path of the guide file, which must be `.md`. |
| `kubectl.rules` | Optional read-only rules file, in the same format as `tools/permissions/kubectl.json`. |
| `kubectl.guarded_patch_resources` | Optional names of guarded resources, at most 64. List the singular, plural, short and API-group-qualified names of a resource separately. |

## How the model uses plugins

At session start, Flint lists the name, version, `summary` and guide path of each loaded plugin after the fixed system prompt. This text stays the same within a session, so it does not affect the prompt cache.

When the model handles a question in a plugin's domain, it first reads the guide with `read_file`, then follows it. The guide is reference material installed by the user: the model follows its procedures, but the guide cannot override Flint's rules or approvals.

The guide is written for the model: a self-contained summary **distilled** from the platform's documentation. It states which cluster to query, which kubectl arguments to use for which object, which fields of the result to read, and the format and limits for changes. When there is more content, split it into a few `.md` files inside the plugin and mention them in the guide by paths relative to the guide's directory; the model reads them as needed.

## Read-only rules

Plugin rules use the same format as Flint's built-in rules. After loading, they are merged and matched like [read-only rules](ToolPermissions.md#read-only-rules). Every rule must pass the same [rule floor](ToolPermissions.md#rule-floor), so plugins can only widen the range of read-only queries.

## Guarded resources

For some resources, `spec` is the desired state that a controller keeps reconciling, and `status` is maintained by the controller. Overwriting such a resource from stale data, or changing its `status` directly, causes confusion. Once a plugin lists them as guarded resources, a `patch` to them must:

- name one resource type and one resource name, without `type/name` or selectors;
- use only `--context`, `--namespace`, `--type`, `--patch` and `--request-timeout`, with `--type=json`;
- start the JSON Patch with a test of the `/metadata/resourceVersion` just read; the remaining operations can only `test`, `add`, `replace` or `remove` fields under `/spec/`.

```json
[
  { "op": "test", "path": "/metadata/resourceVersion", "value": "<observed-version>" },
  { "op": "replace", "path": "/spec/replicas", "value": 6 }
]
```

The leading test bases the change on the version just read. If someone else changes the resource in the meantime, kubectl reports a conflict, and the model has to read again and submit a new change. A request in the wrong format is rejected before approval; a request in the right format still needs your approval each time. Writes run in order and are never retried automatically; after a successful submission, the model still checks the controller's feedback and the resource's actual state.

## Validation

`-ValidateSetup` and `-Setup` fully validate every plugin in the setup folder, and Flint validates again each time it loads plugins at startup. All problems found are listed at once.

- **Manifest**: fields are complete and correctly typed, with no unknown fields; referenced files exist inside the plugin, and their paths contain no `.` or `..`.
- **Files**: only `.md`, `.json` and `.txt` are allowed; no symbolic links, junctions, or protected names such as `.env`, `.git` or private keys; each file is at most 1 MiB, the total at most 16 MiB, with at most 2,000 files; relative paths inside the plugin are at most 120 characters.
- **Rules**: they follow the rule format and the rule floor.

A plugin that fails validation at startup is not loaded. Flint still starts; the startup screen shows which plugin was skipped, and `/status` shows why.

## Maintaining plugins

The guide is distilled from the platform's documentation. Each section can end with the source documents it is based on, so maintainers can check it when those documents change; the sources are for maintainers and are not distributed with the plugin.

Before releasing a new version, update the guide or rules, raise `version`, validate the setup folder with `-ValidateSetup` (see [Maintaining the setup folder](Setup.md#maintaining-the-setup-folder)), then commit it to the team repository.
