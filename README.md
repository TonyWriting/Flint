<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/flint-logo-dark.png" />
    <img src="docs/assets/flint-logo.png" alt="Flint" width="560" />
  </picture>
</p>
<h3 align="center">Lightweight, secure and pluggable AI agent for locked-down Windows devices.</h3>

<p align="center">
  <a href="#quick-start"><strong>Quick start</strong></a> &nbsp;·&nbsp;
  <a href="docs/en/Setup.md"><strong>Setup</strong></a> &nbsp;·&nbsp;
  <a href="docs/en/Plugins.md"><strong>Plugins</strong></a> &nbsp;·&nbsp;
  <a href="docs/en/ToolPermissions.md"><strong>Tools and permissions</strong></a> &nbsp;·&nbsp;
  <a href="README_ZH.md"><strong>简体中文</strong></a>
</p>

## Design principles

- **Lightweight**: Flint itself needs only the built-in Windows PowerShell 5.1 and runs under ConstrainedLanguage mode. The Azure tools reuse the Azure CLI or Azure PowerShell already on the device, and programs that plugins provide, such as kubectl, run as installed.
- **Secure**: Reads run automatically under rules, and every other call waits for your approval, except file writes inside the working directory. Approval depends only on the actual call, and credentials are redacted before they are displayed, logged or sent to the model.
- **Pluggable**: The core provides general mechanisms, and teams add programs, such as kubectl, and operating guides through plugins. Plugins contain only data: a plugin names the programs Flint may run and which of their calls run without approval, so its rules deserve the same review as any automation.
- **Verifiable**: Every session records a full trajectory that you can review or resume. When the outcome of a change is uncertain, Flint marks it and requires the actual state to be checked before continuing.

## Quick start

Flint needs:

- Windows PowerShell 5.1, the built-in `powershell.exe`. Flint supports only this version.
- For the Azure tools: Azure CLI, or the `Az.Accounts` module of Azure PowerShell. Flint reuses their existing sign-in at startup; sign in once in the terminal when needed.
- For programs that plugins provide, such as kubectl: the program on PATH and its own configuration, such as a kubeconfig.

```powershell
git clone --depth 1 https://github.com/TonyWriting/Flint.git
cd Flint
```

### Configure the model

Flint calls the Microsoft Foundry Responses API. The model settings live in `flint.ini` next to `agent.ps1`.

If your team provides a [setup folder](docs/en/Setup.md#setup-folder), run `-Setup` with it once. Flint writes `flint.ini`, installs the team's plugins, then tells you where to get the API key; paste the key after `api_key =` in `flint.ini`.

```powershell
powershell.exe -NoProfile -File .\agent.ps1 -Setup 'https://dev.azure.com/contoso/Project/_git/Repo?path=/team/flint'
```

Without a team setup, copy `flint.example.ini` to `flint.ini` and fill in the Foundry endpoint, deployment name and API key:

```ini
[model]
endpoint = https://<resource>.services.ai.azure.com/openai/v1/responses
deployment = <your-deployment>
context_window = <deployment-context-window-tokens>
reasoning_effort = high
api_key = <your-key>
```

### Start

```powershell
powershell.exe -NoProfile -File .\agent.ps1
```

**The current directory at startup is the working directory**: Flint reads and writes files there and saves session data in its `.flint/` folder. To work in another directory, change to it first, then start Flint by the path of `agent.ps1`.

```powershell
# Ask one question and exit.
powershell.exe -NoProfile -File .\agent.ps1 -Prompt 'Summarize the logs in this directory.'

# Choose a session saved in this working directory and resume it.
powershell.exe -NoProfile -File .\agent.ps1 -Resume

# Skip Azure sign-in and use only file tools and programs from plugins.
powershell.exe -NoProfile -File .\agent.ps1 -NoAzure
```

## Usage

- `/help`: list commands.
- `/status`: show the model, Azure sign-in, context usage, plugins and trajectory location.
- `/continue` (or `/c`): continue an interrupted task.
- Pasted multi-line text, such as an error or a log, is sent as one message; if the last line has no line break, press Enter to send it.
- `/exit`: quit.
- `s`: while Flint is working, stop the current task and keep the conversation.
- `Ctrl+C`: stop and quit; Flint saves the session and shows the `-Resume` command to continue it.

## What it can do

| Tool | Purpose |
|---|---|
| `list_files` | List a directory, page by page |
| `read_file` | Read a text file, page by page |
| `search_text` | Search files for text |
| `write_file` | Create or overwrite a text file |
| `edit_file` | Replace the one matching piece of text in a file |
| `create_directory` | Create a directory |
| `run_command` | Run a program that an installed plugin provides, such as kubectl; never a shell command |
| `azure_request` | Call the Azure Resource Manager REST API |

Reads run automatically: file reads and searches, Azure GET requests, Resource Graph queries that match the rules, and program calls that match a plugin's read-only rules. File writes inside the working directory run directly. Every other change, including writes outside the working directory, other program calls and Azure requests, is shown in full and waits for your `y/n`. Credential files and Flint's own code are protected, so the model cannot rewrite them.

## Documentation

- [Setup](docs/en/Setup.md): the `flint.ini` format, team setup folders and `-Setup`.
- [Plugins](docs/en/Plugins.md): programs and operating guides for a specific platform.
- [Tools and permissions](docs/en/ToolPermissions.md): automatic execution and approval, programs, Azure sign-in, protected paths.
- [Sessions](docs/en/Sessions.md): stopping and continuing, the context budget, parallel execution, trajectories and command-line parameters.
- [Development](docs/en/Development.md): code layout and tests.
- [Writing documentation](docs/en/Documentation.md): what the documentation covers, and what is left to code comments and runtime messages.

## Tests

Tests run offline, with no real keys and no access to Azure or a cluster; see [Development](docs/en/Development.md#running-tests) for how to run them.
