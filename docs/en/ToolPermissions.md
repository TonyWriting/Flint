# Tools and permissions

The model proposes tool calls, and Flint checks permissions before running them: reads and file writes inside the working directory run automatically, other changes need your approval, and credentials and Flint's own code are always protected. The decision depends only on the actual call; the model cannot declare a call read-only. Tools run with the arguments exactly as the model wrote them, and Flint does not rewrite them; a call whose arguments contain Flint's own API key or Azure token does not run. Credentials are still redacted on screen and in the trajectory. This page first explains how approval works, then which program, Azure and local file calls run automatically.

## Approval

For a call outside automatic execution, Flint pauses, shows the purpose the model gave and the full command or HTTP request, then asks `y/n`. The purpose helps you understand the request; whether approval is needed is still decided by Flint from the actual call. When you answer `n`, the call does not run and the turn ends at once, returning to the input prompt; say what you want in your next message, and the model sees the refusal. Without an interactive terminal, calls that need approval do not run.

An approval applies only to the exact same call: a program call needs the same arguments in the same order, the same program path, and the same values of the environment variables its definition lists, such as `KUBECONFIG` for kubectl; an Azure request needs the same account, tenant, method, URI and body. Flint does not check the contents of the files those variables point to, so editing a context in a kubeconfig file changes where an approved command runs. For a write outside the working directory, the approval covers the target directory, its files and subdirectories, but not neighboring directories. Approvals last only for this Flint run: they all end when Flint exits, and a session resumed with `-Resume` starts without approvals. An approved change never becomes a read-only rule, and it is not retried automatically when it fails.

## Programs

`run_command` runs only the programs that installed [plugins](Plugins.md#programs) define; without such a plugin, the model has no `run_command`. Flint runs the program's native `.exe` from PATH and passes the arguments literally, without a shell; `.cmd` and `.bat` wrappers are not run, because `cmd.exe` would parse the arguments again. The program's own configuration, such as a kubeconfig, decides where it connects and how it authenticates, unrelated to the Azure sign-in.

Calls that match one of the plugin's read-only rules run automatically; all others need approval. Flint checks that the rules are well formed, not what they allow, so the plugin decides which calls run without asking. A call that ran with approval may have changed something, so its result asks the model to check the actual state, even when the program exits successfully.

Program output is saved as a result file, like Azure responses (see [Saved results and asynchronous changes](#saved-results-and-asynchronous-changes)).

### Interactive sign-in

Some programs get tokens through a credential helper, which asks for a device code sign-in when the sign-in expires: it prints a web page to open and a code to enter, then waits. The program runs in a background process where nobody sees this prompt. When the program's definition names the prompt, Flint stops the program as soon as the prompt appears and asks in the terminal whether to sign in now. If you answer `y`, the sign-in prompt appears in the terminal, and after you finish signing in in the browser, Flint runs the command again. If you answer `n`, the turn ends at once. When several reads run together, Flint asks once the others have finished, and after the sign-in runs again every read that stopped at the prompt.

Only calls that match a read-only rule are run again this way. Any other call is never run again to sign in, since it could make a change twice; the model first reads the actual state, and that read asks you to sign in. Calls with `--` skip this detection: the arguments after it go to another program, such as one in a container, which may print the same prompt.

## Azure

### Sign-in

Flint signs in to Azure and gets tokens through a **sign-in provider**; the requests themselves are sent by Flint's HTTP client. At startup, Flint uses Azure CLI if it is on PATH; otherwise it imports the `Az.Accounts` module of Azure PowerShell, which is the only module needed, not the full `Az`. Without either, the Azure tools are unavailable. Flint first reuses the provider's existing sign-in and asks you to sign in once in the terminal when needed.

One run uses one fixed account and tenant: Azure CLI uses the tenant of the default subscription, and Azure PowerShell uses the tenant of the current context. To switch tenants, sign in to the target tenant in the terminal first, then start Flint:

```powershell
az login --tenant 'contoso.onmicrosoft.com' --allow-no-subscriptions
# With Azure PowerShell: Connect-AzAccount -Tenant 'contoso.onmicrosoft.com'
powershell.exe -NoProfile -File .\agent.ps1
```

The sign-in is not tied to a subscription: each request names the subscription in its path, so accessing different subscriptions in the same tenant needs no new sign-in, and Azure RBAC checks the permissions. If MFA or Conditional Access requires a new sign-in during a run, restart Flint.

`Az.Accounts` must be trusted by device policy, for example WDAC allowing Microsoft-signed code, or AppLocker allowing the module's directory (`Install-Module Az.Accounts -Scope AllUsers` installs it under Program Files); otherwise Flint reports that the module `could not be loaded`.

If the sign-in provider is missing or blocked by device policy, or the sign-in is cancelled, only the Azure tools are unavailable; the file tools and programs work as usual. When you do not need Azure, start with `-NoAzure` to skip sign-in. `/status` shows the Azure status, sign-in provider, account and tenant.

### Requests that run automatically

`azure_request` only accesses `https://management.azure.com` in the Azure public cloud (Azure Resource Manager, ARM). Authentication always comes from the sign-in above; the model cannot bring its own authentication headers or credentials.

GET requests run automatically. Among POST requests, only Resource Graph resource queries (`/providers/Microsoft.ResourceGraph/resources`) run automatically; the decision looks only at the request's path, version and body structure, not at the KQL or the stated purpose. Other POST requests, and PUT, PATCH and DELETE, need approval.

### Saved results and asynchronous changes

Azure responses and program output are redacted, then saved in full to `.flint/results/<session-id>/` in the working directory. Short results go to the model directly; for a longer result, the model first gets a preview of the beginning and reads the saved file with `read_file` and `search_text` when it needs details, without sending the request again. These files remain after Flint exits; you can clean them up yourself.

Azure may accept a change first and carry it out in the background. The tool then returns "in progress", and the model queries the operation status with GET; the change is complete only when the service reports success, and a reported failure or cancellation is returned as an error. Status queries never repeat the change; if the operation is still running when the tool time limit is reached, you can continue checking later with `/c`.

## Local files

`list_files`, `read_file` and `search_text` run automatically. `write_file`, `edit_file` and `create_directory` run directly in the working directory and its subdirectories; writing outside the working directory needs approval of the target directory (see [Approval](#approval)). The file tools handle text only.

### Protected paths

Credentials and internal paths cannot be read or written: `.env`, `.env.*`, `.ssh`, `.kube`, `.azure`, `credentials`, `credentials.*`, `id_rsa`, `id_ed25519`, files with the extensions `.pem`, `.pfx`, `.p12` and `.key`, `.git` and `.flint`, plus `flint.ini` and the trajectory directory. Reads have two exceptions: text files in the Flint installation directory (the directory of `agent.ps1`) can be read and searched, including `.git`, except `flint.ini` and the credential files above; and the current session's result directory can be read.

Writes also protect Flint's `agent.ps1`, `lib/`, `tools/` and `plugins/`, so the model cannot rewrite Flint's code and rules, and a directory approval cannot lift these protections.

Paths can be relative, or absolute on a local drive. UNC paths, wildcards, NTFS alternate data streams, device names, symbolic links and junctions are rejected.
