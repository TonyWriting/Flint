# Setup

Flint reads its model settings from `flint.ini` next to `agent.ps1`. For personal use, fill it in following `flint.example.ini`. Members of a team usually share one model and one set of [plugins](Plugins.md), so a team can put this shared content in a **setup folder** in an internal repository; each member runs one `-Setup` command, and Flint writes the local `flint.ini` and installs the team's plugins. The API key is neither in the shared folder nor typed into the terminal: `-Setup` leaves `api_key` empty in `flint.ini` for each person to fill in.

## flint.ini

```ini
[model]
endpoint = https://<resource>.services.ai.azure.com/openai/v1/responses
deployment = <deployment>
context_window = <tokens>
reasoning_effort = high
api_key = <key>
api_key_help = Copy the API key from <where your team keeps it>.
```

- `endpoint`: the full HTTPS URL of the Microsoft Foundry Responses API, ending in `/openai/v1/responses`.
- `deployment`: the name of the model deployment.
- `context_window`: the deployment's context window in tokens, request and answer together, as given in the model's specifications. Flint limits the size of each request by it; see [Context budget](Sessions.md#context-budget).
- `reasoning_effort`: `none`, `low`, `medium`, `high`, `xhigh` or `max`. Higher levels think longer before answering. The available values depend on the deployment; when a value is not supported, the model service's error lists the supported ones.
- `api_key`: the API key.
- `api_key_help`: optional; says where to get the key. Flint shows it when `api_key` is empty or the model rejects the key, which usually means it was rotated.

Flint reads only this file, not environment variables.

## Setup folder

```
Flint/                      setup folder, any name
  flint.ini                 shared settings (required), without api_key
  README.md                 optional notes for maintainers
  Plugins/                  optional, one plugin per subfolder
    Example/
      plugin.json
      guide.md
      permissions/kubectl.json
```

The shared `flint.ini` has the same format as above, without `api_key`. Each subfolder of `Plugins/` is a plugin, and its folder name matches the plugin's `name`.

## Running -Setup

`-Setup` accepts three sources and does not need an existing `flint.ini`:

```powershell
# An Azure DevOps folder URL, copied from the folder view in the browser.
powershell.exe -NoProfile -File .\agent.ps1 -Setup 'https://dev.azure.com/contoso/Project/_git/Repo?path=/team/flint'

# A downloaded .zip, or a local folder.
powershell.exe -NoProfile -File .\agent.ps1 -Setup 'C:\Downloads\flint.zip'
powershell.exe -NoProfile -File .\agent.ps1 -Setup 'C:\src\Repo\team\flint'
```

Flint first validates the whole setup folder; if it finds problems, it lists them all and stops without changing anything on the device. After validation, Flint syncs the plugins to `plugins/` in the Flint directory, removing plugins the team has dropped, then writes `flint.ini`: an `api_key` and `reasoning_effort` already set locally are kept, and the model deployment (`endpoint`, `deployment`, `context_window`) always follows the team. When `api_key` is empty, Flint finishes by telling you where to get the key and where to paste it.

When the team updates the model or plugins, run the same command again to sync. Flint sessions started afterward, including sessions resumed with `-Resume`, use the new settings and plugins. When the key is rotated, edit `api_key` in `flint.ini` directly.

For an Azure DevOps URL, switch to the target branch or tag in the browser, open the setup folder, the directory that holds `flint.ini`, and copy the address bar. Flint uses `git` on PATH to download only this folder, signing in through Git Credential Manager. If the download runs into problems, use "Download as Zip" in the browser to download the folder, then pass the zip to `-Setup`.

## Maintaining the setup folder

Before publishing, change `flint.ini` or the plugins, and raise a plugin's `version` when its content changes. Then validate the whole folder and commit it to the team repository:

```powershell
powershell.exe -NoProfile -File .\agent.ps1 -ValidateSetup .\path\to\setup
```
