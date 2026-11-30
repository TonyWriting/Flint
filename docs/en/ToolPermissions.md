# Tools and permissions

The model proposes tool calls, and Flint checks permissions before running them: reads and file writes inside the working directory run automatically, other changes need your approval, and credentials and Flint's own code are always protected. The decision depends only on the actual call; the model cannot declare a call read-only. Tools run with the arguments exactly as the model wrote them, and Flint does not rewrite them; a call whose arguments contain Flint's own API key or Azure token does not run. Credentials are still redacted on screen and in the trajectory. This page first explains how approval works, then which Kubernetes, Azure and local file calls run automatically.

## Approval

For a call outside automatic execution, Flint pauses, shows the purpose the model gave and the full command or HTTP request, then asks `y/n`. The purpose helps you understand the request; whether approval is needed is still decided by Flint from the actual call. When you answer `n`, the call does not run and the turn ends at once, returning to the input prompt; say what you want in your next message, and the model sees the refusal. Without an interactive terminal, calls that need approval do not run.

An approval applies only to the exact same call: a kubectl command needs the same arguments in the same order, the same kubectl program path, and the same values of the `KUBECONFIG` and `KUBERNETES_MASTER` environment variables, and an Azure request needs the same account, tenant, method, URI and body. Flint does not check the contents of the kubeconfig file, so editing a context in it changes where an approved command runs. For a write outside the working directory, the approval covers the target directory, its files and subdirectories, but not neighboring directories. Approvals last only for this Flint run: they all end when Flint exits, and a session resumed with `-Resume` starts without approvals. An approved change never becomes a read-only rule, and it is not retried automatically when it fails.

## Kubernetes

`run_command` currently runs only kubectl; other programs and shell commands are rejected. It uses `kubectl.exe` on PATH and the existing kubeconfig; cluster authentication comes from the kubeconfig and is unrelated to the Azure sign-in. Arguments are passed to kubectl literally, without a shell. Every request names `--context`, and requests for namespaced resources also name `--namespace`, so there is no need to switch the global context. Interactive `kubectl edit` is not available.

kubectl output is saved as a result file, like Azure responses (see [Saved results and asynchronous changes](#saved-results-and-asynchronous-changes)). A successful exit of a command that makes a change only means the change was submitted; confirm the actual state with another query.

### Interactive sign-in

Some kubeconfigs get tokens from a credential plugin, which asks for a device code sign-in when the sign-in expires: it prints a web page to open and a code to enter, then waits. kubectl runs in a background process where nobody sees this prompt, so Flint stops kubectl as soon as it detects the prompt and asks in the terminal whether to sign in now. If you answer `y`, the plugin's sign-in prompt appears in the terminal, and after you finish signing in in the browser, Flint runs the command again. If you answer `n`, the turn ends at once.

Only read-only commands are run again this way. A command that makes a change is never run again to sign in, since that would make the change twice; the model first reads the actual state, and that read asks you to sign in. `exec`, `attach`, `run`, `debug` and commands with `--` skip this detection, because programs in the container may print the same prompt.

### Read-only rules

kubectl commands that match a **read-only rule** run automatically; all others need approval. Rules come from two sources, loaded once at session start:

- `tools/permissions/kubectl.json`: rules for standard resources that ship with Flint, including `get`/`describe` for Pods, Events, Deployments and others, `logs` for the recent log of a single Pod, and `config get-contexts`, `api-resources` and `explain`.
- Rules in installed [plugins](Plugins.md): queries of the platform's custom resources (CRDs).

Rules match by command structure: the command words come first, and the options after them can be in any order and can be written as `--name=value`. Every argument value must satisfy the rule; an unlisted or repeated option, or a missing required option, means no match. When `get` or `describe` queries several resource types at once (for example `pods,services`), each resource type needs a matching rule for the whole command to run automatically. The rule below allows querying Pods in namespace `ns` of `cluster`:

```json
{
  "version": 1,
  "executor": "kubectl",
  "rules": [{
    "command": ["get", "pods"],
    "read_only": true,
    "options": {
      "--context": {"required": true, "values": ["cluster"]},
      "--namespace": {"required": true, "values": ["ns"]}
    }
  }]
}
```

`values` lists fixed values, `pattern` checks variable values with a regular expression, and `switch: true` marks a flag without a value; positional arguments after the command are limited by `positionals.max` and `positionals.pattern`. Every rule must state `read_only: true`.

### Rule floor

Every rule, whether from Flint or a plugin, must pass the same floor when it is loaded:

- The command can only be `get <resource>`, `describe <resource>`, `explain`, `api-resources`, `version`, `logs`, `config get-contexts` or `config current-context`; `get` and `describe` must name one resource type.
- The resource cannot be a Secret (`secret`, `secrets` or their API-group-qualified forms).
- Options are limited to `--context`, `--namespace`, `--all-namespaces`, `--output`, `--selector`, `--field-selector`, `--request-timeout`, `--api-group`, `--api-version`, `--recursive`, `--namespaced`, `--client` and `--chunk-size`. Options that change the connection target, identity or mode of execution, such as `--raw`, `--kubeconfig`, `--server`, `--token`, `--as` and `--watch`, therefore cannot be allowed by any rule.
- `get`, `describe`, `explain`, `api-resources` and `logs` rules must make `--context` required, so that a command never falls through to the current default cluster.
- `logs` reads only the recent output of one named Pod: options are limited to `--context`, `--namespace`, `--container`, `--previous`, `--timestamps`, `--tail`, `--since` and `--request-timeout`; `--namespace` and `--tail` are required, `--tail` is at most 1,000 lines and `--since` at most 1 hour. Logs may contain business data; like other output, they are redacted for credentials before they are sent to the model.
- A query across namespaces can only be `get`, must make both `--all-namespaces` and `--selector` required, and cannot also take `--namespace`. Finding which namespaces hold objects with a given label can run automatically; an unfiltered list of the whole cluster still needs approval.

This floor means plugins can only widen the range of read-only queries, and commands that make changes are always approved one by one. The one other thing a plugin can do is list some resources as [guarded resources](Plugins.md#guarded-resources), which requires a stricter format for a `patch` to them.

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

If the sign-in provider is missing or blocked by device policy, or the sign-in is cancelled, only the Azure tools are unavailable; the file and Kubernetes tools work as usual. When you do not need Azure, start with `-NoAzure` to skip sign-in. `/status` shows the Azure status, sign-in provider, account and tenant.

### Requests that run automatically

`azure_request` only accesses `https://management.azure.com` in the Azure public cloud (Azure Resource Manager, ARM). Authentication always comes from the sign-in above; the model cannot bring its own authentication headers or credentials.

GET requests run automatically. Among POST requests, only Resource Graph resource queries (`/providers/Microsoft.ResourceGraph/resources`) run automatically; the decision looks only at the request's path, version and body structure, not at the KQL or the stated purpose. Other POST requests, and PUT, PATCH and DELETE, need approval.

### Saved results and asynchronous changes

Azure responses and kubectl output are redacted, then saved in full to `.flint/results/<session-id>/` in the working directory. Short results go to the model directly; for a longer result, the model first gets a preview of the beginning and reads the saved file with `read_file` and `search_text` when it needs details, without sending the request again. These files remain after Flint exits; you can clean them up yourself.

Azure may accept a change first and carry it out in the background. The tool then returns "in progress", and the model queries the operation status with GET; the change is complete only when the service reports success, and a reported failure or cancellation is returned as an error. Status queries never repeat the change; if the operation is still running when the tool time limit is reached, you can continue checking later with `/c`.

## Local files

`list_files`, `read_file` and `search_text` run automatically. `write_file`, `edit_file` and `create_directory` run directly in the working directory and its subdirectories; writing outside the working directory needs approval of the target directory (see [Approval](#approval)). The file tools handle text only.

### Protected paths

Credentials and internal paths cannot be read or written: `.env`, `.env.*`, `.ssh`, `.kube`, `.azure`, `credentials`, `credentials.*`, `id_rsa`, `id_ed25519`, files with the extensions `.pem`, `.pfx`, `.p12` and `.key`, `.git` and `.flint`, plus `flint.ini` and the trajectory directory. Reads have two exceptions: text files in the Flint installation directory (the directory of `agent.ps1`) can be read and searched, including `.git`, except `flint.ini` and the credential files above; and the current session's result directory can be read.

Writes also protect Flint's `agent.ps1`, `lib/`, `tools/` and `plugins/`, so the model cannot rewrite Flint's code and rules, and a directory approval cannot lift these protections.

Paths can be relative, or absolute on a local drive. UNC paths, wildcards, NTFS alternate data streams, device names, symbolic links and junctions are rejected.
