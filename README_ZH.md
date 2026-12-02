<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/flint-logo-dark.png" />
    <img src="docs/assets/flint-logo.png" alt="Flint" width="560" />
  </picture>
</p>
<h3 align="center">面向受限 Windows 设备的轻量、安全、可插拔 AI Agent。</h3>

<p align="center">
  <a href="#快速开始"><strong>快速开始</strong></a> &nbsp;·&nbsp;
  <a href="docs/zh/Setup.md"><strong>配置</strong></a> &nbsp;·&nbsp;
  <a href="docs/zh/Plugins.md"><strong>插件</strong></a> &nbsp;·&nbsp;
  <a href="docs/zh/ToolPermissions.md"><strong>工具与权限</strong></a> &nbsp;·&nbsp;
  <a href="README.md"><strong>English</strong></a>
</p>

## 设计原则

- **轻量**：Flint 本身只需要系统自带的 Windows PowerShell 5.1，可以在 ConstrainedLanguage 下运行；Azure 工具复用设备上已有的 Azure CLI 或 Azure PowerShell，插件提供的程序（例如 kubectl）直接使用设备上安装的版本。
- **安全**：只读操作按规则自动执行，其余调用都先经过你批准，工作目录内的文件写入除外。是否需要批准只看实际调用，凭据在显示、记录和发给模型前脱敏。
- **可插拔**：内核提供通用机制，团队通过插件补充程序（例如 kubectl）和操作指南。插件只包含数据：插件写明 Flint 可以运行哪些程序、其中哪些调用无需审批，所以它的规则和任何自动化一样需要审查。
- **可验证**：每个会话都记录完整轨迹，可以回看，也可以恢复。修改结果不确定时明确标出，并要求先核实实际状态再继续。

## 快速开始

运行 Flint 需要：

- Windows PowerShell 5.1，即系统自带的 `powershell.exe`。Flint 只支持这个版本。
- 使用 Azure 工具时：Azure CLI，或 Azure PowerShell 的 `Az.Accounts` 模块。Flint 启动时复用它们已有的登录，需要时在终端中登录一次。
- 使用插件提供的程序（例如 kubectl）时：PATH 中有这个程序，并已配置好它自己的配置，例如 kubeconfig。

```powershell
git clone --depth 1 https://github.com/TonyWriting/Flint.git
cd Flint
```

### 配置模型

Flint 调用 Microsoft Foundry 的 Responses 接口，模型配置写在 `agent.ps1` 旁边的 `flint.ini` 中。

团队提供了[配置文件夹](docs/zh/Setup.md#配置文件夹)时，用它运行一次 `-Setup`。Flint 会生成 `flint.ini`、安装团队的插件，然后提示去哪里取 API key；把 key 粘贴到 `flint.ini` 中 `api_key =` 之后即可。

```powershell
powershell.exe -NoProfile -File .\agent.ps1 -Setup 'https://dev.azure.com/contoso/Project/_git/Repo?path=/team/flint'
```

没有团队配置时，把 `flint.example.ini` 复制为 `flint.ini`，填写 Foundry 的 endpoint、部署名和 API key：

```ini
[model]
endpoint = https://<resource>.services.ai.azure.com/openai/v1/responses
deployment = <your-deployment>
context_window = <deployment-context-window-tokens>
reasoning_effort = high
api_key = <your-key>
```

### 启动

```powershell
powershell.exe -NoProfile -File .\agent.ps1
```

**启动时的当前目录就是工作目录**：Flint 在这里读写文件，并把会话数据保存到其中的 `.flint/`。要在其他目录工作，先进入该目录，再用 `agent.ps1` 的路径启动。

```powershell
# Ask one question and exit.
powershell.exe -NoProfile -File .\agent.ps1 -Prompt 'Summarize the logs in this directory.'

# Choose a session saved in this working directory and resume it.
powershell.exe -NoProfile -File .\agent.ps1 -Resume

# Skip Azure sign-in and use only file tools and programs from plugins.
powershell.exe -NoProfile -File .\agent.ps1 -NoAzure
```

## 使用

- `/help`：列出命令。
- `/status`：查看模型、Azure 登录、上下文用量、插件和轨迹位置。
- `/continue`（简写 `/c`）：继续被中止的任务。
- 粘贴多行文本（如报错或日志）时，整段作为一条消息发送；最后一行没有换行时，按 Enter 发送。
- `/exit`：退出。
- `s`：Flint 工作时按下，停止当前任务，保留对话。
- `Ctrl+C`：停止并退出，保存会话并显示继续用的 `-Resume` 命令。

## 能做什么

| 工具 | 用途 |
|---|---|
| `list_files` | 分页列出目录 |
| `read_file` | 分页读取文本文件 |
| `search_text` | 在文件中搜索关键词 |
| `write_file` | 新建或覆盖文本文件 |
| `edit_file` | 替换文件中唯一匹配的一段文本 |
| `create_directory` | 创建目录 |
| `run_command` | 运行已安装插件提供的程序，例如 kubectl；不运行 shell 命令 |
| `azure_request` | 调用 Azure Resource Manager REST API |

读取类操作自动执行：文件读取与搜索、Azure GET、符合规则的 Resource Graph 查询，以及匹配插件只读规则的程序调用。工作目录内的文件写入直接执行；其他修改，包括工作目录外的写入、其余的程序调用和 Azure 请求，都先展示完整内容，由你回答 `y/n`。凭据文件和 Flint 自身的代码受保护，模型无法改写。

## 文档

- [配置](docs/zh/Setup.md)：`flint.ini` 的格式，团队配置文件夹与 `-Setup`。
- [插件](docs/zh/Plugins.md)：为特定平台补充程序和操作指南。
- [工具与权限](docs/zh/ToolPermissions.md)：自动执行与审批、程序、Azure 登录、受保护的路径。
- [会话](docs/zh/Sessions.md)：中止与继续、上下文预算、并行执行、轨迹和命令行参数。
- [开发](docs/zh/Development.md)：代码布局和测试。
- [文档写作](docs/zh/Documentation.md)：文档写什么，哪些交给代码注释和运行时提示。

## 测试

测试离线运行，不需要真实密钥，也不访问 Azure 或集群；运行方式见[开发](docs/zh/Development.md#运行测试)。
