# Plugins

Flint comes with general capabilities: reading and writing local files and calling Azure Resource Manager. Command-line programs such as kubectl, and a platform's own resources, operating procedures and documentation, come in through **plugins**.

A plugin is a **data-only folder**: Flint never runs anything in it. It gives Flint two things:

1. **Programs**: which command-line programs `run_command` may run, and which of their calls run without approval;
2. **Knowledge**: an operating guide that helps the model understand the platform and know how to use its programs.

Plugins live under `Plugins/` in the team's [setup folder](Setup.md#setup-folder) and are maintained in the team's own repository. `-Setup` installs them to the Git-ignored `plugins/` in the Flint directory, so the Flint repository itself contains nothing platform-specific. `plugins/` is write-protected: the model's file tools cannot modify installed plugins, so the model cannot rewrite its own rules.

## Plugin layout

```
example/
  plugin.json                 manifest (required)
  guide.md                    operating guide (required)
  commands/kubectl.json       a program the plugin provides (optional)
```

```json
{
  "schema_version": 1,
  "name": "example",
  "version": "1.0.0",
  "summary": "kubectl work on the widgets platform: widgets are reconciled by the example controller.",
  "guide": "guide.md",
  "commands": ["commands/kubectl.json"]
}
```

| Field | Meaning |
|---|---|
| `schema_version` | Manifest format version, currently `1`. Flint rejects versions it does not know. |
| `name` | 2 to 32 lowercase letters, digits or hyphens, starting with a letter. It sets the install directory `plugins/<name>/`, and the plugin's folder name in the setup folder must match it (case-insensitive). |
| `version` | In `MAJOR.MINOR.PATCH` format, shown at startup and in `/status`; raise it whenever the plugin's content changes. |
| `summary` | One line of 1 to 400 characters that tells the model which domain the plugin covers. |
| `guide` | Relative path of the guide file, which must be `.md`. |
| `commands` | Optional list of 1 to 16 [program definitions](#programs), one `.json` file per program. |

## How the model uses plugins

At session start, Flint lists the name, version, `summary`, guide path and programs of each loaded plugin after the fixed system prompt, and `run_command` lists each program with its `description`. This text stays the same within a session, so it does not affect the prompt cache.

When the model handles a question in a plugin's domain, it first reads the guide with `read_file`, then follows it. The guide is reference material installed by the user: the model follows its procedures, but the guide cannot override Flint's rules or approvals.

The guide is written for the model: a self-contained summary **distilled** from the platform's documentation. It states which program and arguments to use for which task, which fields of the result to read, and the format and limits for changes. When there is more content, split it into a few `.md` files inside the plugin and mention them in the guide by paths relative to the guide's directory; the model reads them as needed.

Write each paragraph and list item of the guide on one line, without wrapping it. The model reads and searches files line by line: a phrase split across lines cannot be found, and a match shows only the part of the item on its line.

## Programs

A program definition names one program, the calls of it that run without approval, and what Flint watches when it runs:

```json
{
  "version": 1,
  "executor": "kubectl",
  "description": "Kubernetes command-line tool.",
  "environment": ["KUBECONFIG", "KUBERNETES_MASTER"],
  "sign_in_prompt": "(?i)\\bopen the page\\s+https://\\S+\\s+and enter the code\\s+\\S+",
  "rules": [{
    "command": ["get", "pods"],
    "read_only": true,
    "options": {
      "--context": {"required": true, "pattern": "^[A-Za-z0-9][A-Za-z0-9_.:/@-]{0,255}$"},
      "--namespace": {"required": true, "pattern": "^[a-z0-9][a-z0-9.-]{0,62}$"},
      "--output": {"values": ["json", "yaml"]}
    },
    "positionals": {"max": 1, "pattern": "^[a-z0-9][a-z0-9.-]{0,252}$"}
  }]
}
```

| Field | Meaning |
|---|---|
| `version` | Format version, currently `1`. |
| `executor` | The program name the model uses, such as `kubectl`. Flint runs the native `.exe` of that name on PATH. `azure` and `files` are reserved. |
| `description` | Optional, one line of 1 to 200 characters that says what the program is, shown to the model next to its name in `run_command`. How to use it belongs in the guide. |
| `environment` | Optional, at most 16 environment variables that choose what the program acts on, such as its configuration file. Their values are shown at approval, belong to it (see [Approval](ToolPermissions.md#approval)) and are recorded in the trajectory, so a name that looks like a credential, such as `GITHUB_TOKEN`, is refused. |
| `sign_in_prompt` | Optional regular expression for the interactive sign-in prompt the program can print, so that Flint can offer the sign-in (see [Interactive sign-in](ToolPermissions.md#interactive-sign-in)). |
| `rules` | Read-only rules: the calls that run without approval. With an empty list, every call needs approval. |

A rule matches by command structure: the words in `command` come first, and the options after them can be in any order and can be written as `--name=value`. Every argument value must satisfy the rule; an unlisted or repeated option, or a missing required option, means no match. `values` lists fixed values, `pattern` checks variable values with an anchored regular expression, and `switch: true` marks a flag without a value; positional arguments are limited by `positionals.max` and `positionals.pattern`. Every rule states `read_only: true` and allows at least one argument, since every call has one. A call matches one rule as a whole, so `get pods,services` matches neither a `get pods` nor a `get services` rule.

**The plugin decides what runs without approval.** Flint checks that a definition is well formed, not what its rules allow: a rule that matches a call that changes something lets that call run without asking. Write rules only for calls that never change anything, and give each option fixed values or a narrow pattern. Leave out options that run another program, read local files, change the target or identity, or write files, such as kubectl's `--raw`, `--kubeconfig`, `--server`, `--token` and `--as`. Reviewing a plugin's rules is reviewing what Flint may do without asking.

**Programs Flint defines.** Flint can define programs itself, in the same format in `tools/commands/`; it currently defines none. When a plugin defines a program of the same name, the plugin's definition replaces Flint's whole. When several plugins define the same program, they share it: each adds its rules, environment variables and sign-in prompt, and the first plugin by name that gives a description describes it. `/status` shows where each program's definition comes from.

## Validation

`-ValidateSetup` and `-Setup` fully validate every plugin in the setup folder, and Flint validates again each time it loads plugins at startup. All problems found are listed at once.

- **Manifest**: fields are complete and correctly typed, with no unknown fields; referenced files exist inside the plugin, and their paths contain no `.` or `..`.
- **Files**: only `.md`, `.json` and `.txt` are allowed; no symbolic links, junctions, or protected names such as `.env`, `.git` or private keys; each file is at most 1 MiB, the total at most 16 MiB, with at most 2,000 files; relative paths inside the plugin are at most 120 characters.
- **Programs**: each definition follows the format above, with a valid program name and variable names, anchored patterns and rules marked read-only; a plugin defines each program once.

A plugin that fails validation at startup is not loaded. Flint still starts; the startup screen shows which plugin was skipped, and `/status` shows why.

## Maintaining plugins

The guide is distilled from the platform's documentation. Keep the list of source documents in the team repository, for example in the README of the [setup folder](Setup.md#setup-folder), so maintainers can check the guide when those documents change. Leave the sources out of the guide: the model cannot open them.

Before releasing a new version, update the guide or program definitions, raise `version`, validate the setup folder with `-ValidateSetup` (see [Maintaining the setup folder](Setup.md#maintaining-the-setup-folder)), then commit it to the team repository.
