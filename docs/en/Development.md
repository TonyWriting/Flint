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
| `tools/Commands.ps1` | Running the programs that plugins define: finding the executable, passing literal arguments, sign-in detection and saving the output. Programs that Flint itself defines would go in `tools/commands/`; it defines none. |
| `tools/azure/` | Azure authentication, authorization and ARM requests. |
| `tools/Worker.ps1` | Entry point of the tool subprocess; validates the request and dispatches it to the tool. `read_file` and `search_text` on a file of at most 8 MiB, the `json_path` limit, run directly in the main process without a subprocess; larger files and directory listings have no upper bound on their work, so they still run in a subprocess, within the tool time limit and stoppable at once. |
| `tests/` | Offline tests, organized like the code. |

To decide where code belongs, look at what it is responsible for: Windows process argument escaping belongs in `lib/Runtime.ps1`, Azure token acquisition in `tools/azure/Auth.ps1`, and running a program in `tools/Commands.ps1`. Code specific to one tool stays in that tool's directory, even when it is called from several places.

`run_command` does not depend on any particular program. Each program comes from a definition, in a plugin or in `tools/commands/`, that names the executable, a description for the model, its read-only rules, the environment variables that belong to an approval and its sign-in prompt. `lib/Permissions.ps1` reads and merges the definitions and matches calls against the rules, `tools/Registry.ps1` offers the defined programs to the model, and `tools/Commands.ps1` runs them. A new program therefore needs only a definition, not code.

## Running tests

Run from the Flint directory:

```powershell
powershell.exe -NoProfile -NonInteractive -File .\tests\Run.Tests.ps1

# Run one area while developing, by suite path relative to tests\.
powershell.exe -NoProfile -NonInteractive -File .\tests\Run.Tests.ps1 -Filter 'tools\azure\*'
```

`Run.Tests.ps1` finds every `*.Tests.ps1` under `tests\`, so a new suite only needs to go in the matching directory. Each suite runs in its own Windows PowerShell 5.1 process under ConstrainedLanguage, with temporary directories and mocked model, Azure and programs, so it needs no real keys and no network. The suites define kubectl in `tests/fixtures/commands/` the way Flint would define a program itself. The device's own execution policy and a real Azure sign-in still need to be verified in the target environment.

## Manual preview

The automated tests simulate the exit flow; the effect of pressing `Ctrl+C` in a real console is checked by hand with an offline preview:

```powershell
powershell.exe -NoProfile -File .\tests\previews\Preview.Exit.ps1
```

Enter a message when prompted, and press `Ctrl+C` after the answer arrives. The preview then checks that the session and token usage were saved completely, and shows `Console exit verification passed` when they were. With `-ResumeSaved`, the preview first resumes a saved conversation and checks that exiting after the resume keeps the same session ID.

## Continuous integration

GitHub Actions runs the same `tests\Run.Tests.ps1` on every PR and every push to `main`.
