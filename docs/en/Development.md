# Development

Flint has three parts: the entry script, the runtime and the model tools. `lib/` is the agent's runtime, responsible for the conversation, sessions, permissions and process control. `tools/` holds the capabilities the model can call, such as `read_file`, `run_command` and `azure_request`; one tool can be implemented by several scripts working together. When the runtime dispatches a tool, it calls the registrations and implementations in `tools/`.

## Code layout

| Location | Responsibility |
|---|---|
| `agent.ps1` | CLI entry point, module loading, interactive commands and the `-Setup` entry. |
| `lib/` | Conversation loop, sessions and trajectories, model calls, context budget, permission matching, tool execution and parallel scheduling, process control and the terminal UI. The system prompt is in `lib/Config.ps1`. |
| `lib/Plugins.ps1`, `lib/Setup.ps1` | Plugin validation and loading; setup folder validation and `-Setup`. |
| `tools/Registry.ps1` | Model tool names, parameter schemas, usage notes and argument validation. |
| `tools/Files.ps1`, `Reading.ps1`, `Searching.ps1` | File operations, paged reads and text search. |
| `tools/Commands.ps1`, `tools/permissions/` | kubectl execution, change constraints for guarded resources, and the standard Kubernetes read-only rules. |
| `tools/azure/` | Azure authentication, authorization and ARM requests. |
| `tools/Worker.ps1` | Entry point of the tool subprocess; validates the request and dispatches it to the tool. `read_file` and `search_text` on a file of at most 8 MiB, the `json_path` limit, run directly in the main process without a subprocess; larger files and directory listings have no upper bound on their work, so they still run in a subprocess, within the tool time limit and stoppable at once. |
| `tests/` | Offline tests, organized like the code. |

To decide where code belongs, look at what it is responsible for: Windows process argument escaping belongs in `lib/Runtime.ps1`, Azure token acquisition in `tools/azure/Auth.ps1`, and kubectl argument constraints in `tools/Commands.ps1`. Code specific to one tool stays in that tool's directory, even when it is called from several places.

`run_command` is organized by executor: each call names the program to run, and read-only rules and session approvals are kept per executor; this part, in `lib/Permissions.ps1`, does not depend on any particular program. kubectl is currently the only executor. Finding the program, argument constraints, sign-in detection, and splitting a read of several resource types to match rules are all implemented for kubectl in `tools/Commands.ps1`, and the plugin manifest has only a `kubectl` entry. To add an executor, allow the new `executor` value in `tools/Registry.ps1`, implement these parts for the new program, and provide its own read-only rules file.

## Running tests

Run from the Flint directory:

```powershell
powershell.exe -NoProfile -NonInteractive -File .\tests\Run.Tests.ps1

# Run one area while developing, by suite path relative to tests\.
powershell.exe -NoProfile -NonInteractive -File .\tests\Run.Tests.ps1 -Filter 'tools\azure\*'
```

`Run.Tests.ps1` finds every `*.Tests.ps1` under `tests\`, so a new suite only needs to go in the matching directory. Each suite runs in its own Windows PowerShell 5.1 process under ConstrainedLanguage, with temporary directories and mocked model, Azure and kubectl, so it needs no real keys and no network. The device's own execution policy and a real Azure sign-in still need to be verified in the target environment.

## Manual preview

The automated tests simulate the exit flow; the effect of pressing `Ctrl+C` in a real console is checked by hand with an offline preview:

```powershell
powershell.exe -NoProfile -File .\tests\previews\Preview.Exit.ps1
```

Enter a message when prompted, and press `Ctrl+C` after the answer arrives. The preview then checks that the session and token usage were saved completely, and shows `Console exit verification passed` when they were. With `-ResumeSaved`, the preview first resumes a saved conversation and checks that exiting after the resume keeps the same session ID.

## Continuous integration

GitHub Actions runs the same `tests\Run.Tests.ps1` on every PR and every push to `main`.
