# 工具与权限

Flint 的工具由模型提出调用，Flint 在执行前检查权限：只读操作和工作目录内的文件写入自动执行，其他修改需要你批准，凭据和 Flint 自身的代码始终受保护。判断只看实际调用，模型无法自行声明某个调用是只读的。工具按模型给出的参数原样执行，Flint 不改写其中的内容；参数里出现 Flint 自己的 API key 或 Azure token 时，这次调用不执行。屏幕显示和轨迹中的凭据照常脱敏。下面先说明审批怎样生效，再分别说明程序、Azure 和本地文件哪些调用自动执行。

## 审批

不在自动执行范围内的调用，Flint 会先暂停，展示模型给出的用途说明和完整的命令或 HTTP 请求，再询问 `y/n`。用途说明帮助你理解请求，是否需要审批仍由 Flint 按实际调用判断。回答 `n` 时，这次调用不执行，这一轮也随即结束，回到输入提示；在下一条消息里说明想怎么做，模型会看到这次拒绝。无法交互时，需要审批的调用不执行。

一次批准只对完全相同的调用生效：程序调用要求参数及其顺序、程序路径，以及它的定义列出的环境变量（例如 kubectl 的 `KUBECONFIG`）的值都相同；Azure 请求要求账户、tenant、method、URI 和 body 都相同。Flint 不检查这些变量指向的文件内容，在 kubeconfig 文件中修改 context 会改变已批准命令的执行目标。工作目录外的写入批准的是目标目录，覆盖其中的文件和子目录，不覆盖相邻目录。批准只在这次 Flint 运行内有效，退出后全部失效，用 `-Resume` 恢复的会话也从没有批准开始。批准过的修改不会变成只读规则，失败时也不会自动重试。

## 程序

`run_command` 只运行已安装[插件](Plugins.md#程序)定义的程序；没有这样的插件时，模型没有 `run_command` 这个工具。Flint 运行 PATH 中该程序的原生 `.exe`，参数按字面值传入，不经过 shell；`.cmd` 和 `.bat` 包装脚本不会运行，因为 `cmd.exe` 会重新解析参数。程序连接到哪里、怎样认证，由它自己的配置决定，例如 kubeconfig，与 Azure 登录无关。

匹配插件只读规则的调用自动执行，其他调用都需要审批。Flint 检查规则的格式，不判断规则放行的内容，所以哪些调用无需询问由插件决定。经过审批执行的调用可能已经改变了状态，即使程序成功退出，它的结果也会要求模型核实实际状态。

程序的输出和 Azure 响应一样保存为结果文件（见[结果文件与异步修改](#结果文件与异步修改)）。

### 交互式登录

有些程序通过凭据助手获取 token，登录过期时会要求设备码登录：提示打开一个网页并输入代码，然后一直等待。程序在后台进程中运行，这条提示没人看得到。程序的定义写明了这条提示时，Flint 一检测到它就停止程序，并在终端询问是否现在登录。回答 `y`，登录提示直接显示在终端，在浏览器中完成登录后，Flint 重新运行这条命令；回答 `n` 时，这一轮随即结束。几个读取同时运行时，Flint 等其他调用结束后只询问一次，登录后重新运行所有停在提示处的读取。

只有匹配只读规则的调用会这样重跑。其他调用不会为了登录而重跑，那可能把修改执行两次；模型会先读取实际状态，这次读取会请你登录。带 `--` 的调用不做这项检测：`--` 之后的参数交给另一个程序，例如容器里的程序，它也可能打印同样的提示。

## Azure

### 登录

Flint 借助一个**认证来源**登录 Azure 并获取 token，请求本身由 Flint 的 HTTP 客户端发送。启动时，PATH 中有 Azure CLI 就使用它，否则导入 Azure PowerShell 的 `Az.Accounts` 模块，只需这一个模块，不需要完整的 `Az`；两者都没有时，Azure 工具不可用。Flint 先复用认证来源已有的登录，需要时在终端中登录一次。

一次运行固定使用一个账户和 tenant：Azure CLI 取默认订阅所在的 tenant，Azure PowerShell 取当前 context 的 tenant。要换 tenant，先在终端登录目标 tenant，再启动 Flint：

```powershell
az login --tenant 'contoso.onmicrosoft.com' --allow-no-subscriptions
# With Azure PowerShell: Connect-AzAccount -Tenant 'contoso.onmicrosoft.com'
powershell.exe -NoProfile -File .\agent.ps1
```

登录不绑定 subscription：每个请求在路径中写明订阅，同一 tenant 下访问不同订阅无需重新登录，权限由 Azure RBAC 检查。运行中途若 MFA 或 Conditional Access 要求重新登录，重新启动 Flint 即可。

`Az.Accounts` 必须被设备策略信任，例如 WDAC 允许 Microsoft 签名的代码，或 AppLocker 允许模块所在目录（`Install-Module Az.Accounts -Scope AllUsers` 会安装到 Program Files）；否则 Flint 报告模块 `could not be loaded`。

认证来源缺失、被设备策略阻止或登录被取消时，只有 Azure 工具不可用，文件工具和程序照常工作。不需要 Azure 时用 `-NoAzure` 启动，跳过登录。`/status` 显示 Azure 状态、认证来源、账户和 tenant。

### 自动执行的请求

`azure_request` 只访问 Azure 公有云的 `https://management.azure.com`（Azure Resource Manager，ARM）。认证统一来自上面的登录，模型不能自带认证 header 或凭据。

GET 请求自动执行。POST 中只有 Resource Graph 资源查询（`/providers/Microsoft.ResourceGraph/resources`）自动执行，判断只看请求的路径、版本和 body 结构，与 KQL 内容和用途说明无关。其他 POST，以及 PUT、PATCH、DELETE，都需要审批。

### 结果文件与异步修改

Azure 响应和程序输出先脱敏，再完整保存到工作目录的 `.flint/results/<session-id>/`。较短的结果直接交给模型；较长的结果，模型先收到开头的预览，需要细节时用 `read_file` 和 `search_text` 读取保存的文件，不会重新发送请求。这些文件在 Flint 退出后保留，可以自行清理。

Azure 可能先接受修改，再在后台执行。这时工具返回“处理中”，模型随后用 GET 查询操作状态，服务报告成功才算完成，报告失败或取消时作为错误返回。状态查询不会重复执行修改；超过工具时限仍未完成时，可以稍后用 `/c` 继续查询。

## 本地文件

`list_files`、`read_file` 和 `search_text` 自动执行。`write_file`、`edit_file` 和 `create_directory` 在工作目录及其子目录中直接执行；写入工作目录以外的位置需要批准目标目录（见[审批](#审批)）。文件工具只处理文本。

### 受保护的路径

凭据和内部路径禁止读写：`.env`、`.env.*`、`.ssh`、`.kube`、`.azure`、`credentials`、`credentials.*`、`id_rsa`、`id_ed25519`，扩展名为 `.pem`、`.pfx`、`.p12`、`.key` 的文件，`.git`、`.flint`，以及 `flint.ini` 和轨迹目录。读取有两个例外：Flint 安装目录（`agent.ps1` 所在目录）中的文本文件可以读取和搜索，包括 `.git`，但 `flint.ini` 和上面列出的凭据文件除外；当前会话的结果目录也可以读取。

写入时还额外保护 Flint 的 `agent.ps1`、`lib/`、`tools/` 和 `plugins/`，因此模型无法改写 Flint 的代码和规则，目录批准也不能解除这些保护。

路径可以是相对路径或本地盘符的绝对路径。UNC 路径、通配符、NTFS 备用数据流、设备名、符号链接和 junction 都会被拒绝。
