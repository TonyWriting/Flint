# 插件

Flint 自带通用能力：读写本地文件、调用 Azure Resource Manager。kubectl 这类命令行程序，以及特定平台自己的资源、运维流程和文档，通过**插件**加入。

插件是一个**只包含数据的文件夹**，Flint 从不执行其中的任何内容。它为 Flint 提供两样东西：

1. **程序**：`run_command` 可以运行哪些命令行程序，以及其中哪些调用无需审批；
2. **知识**：一份操作指南，让模型理解这个平台、知道该怎么用它的程序。

插件放在团队[配置文件夹](Setup.md#配置文件夹)的 `Plugins/` 下，维护在团队自己的仓库中，由 `-Setup` 安装到 Flint 目录下被 Git 忽略的 `plugins/`，因此 Flint 仓库本身不包含任何平台专有内容。`plugins/` 受写保护，模型的文件工具无法修改已安装的插件，也就无法改写自己的规则。

## 插件的组成

```
example/
  plugin.json                 清单（必需）
  guide.md                    操作指南（必需）
  commands/kubectl.json       插件提供的一个程序（可选）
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

| 字段 | 含义 |
|---|---|
| `schema_version` | 清单格式版本，当前为 `1`。Flint 拒绝不认识的版本。 |
| `name` | 2～32 个小写字母、数字或连字符，以字母开头；决定安装目录 `plugins/<name>/`，配置文件夹中的插件文件夹名需与它相同（不区分大小写）。 |
| `version` | `MAJOR.MINOR.PATCH` 格式，显示在启动界面和 `/status` 中；插件内容变化时提升它。 |
| `summary` | 一行说明，1～400 个字符，告诉模型这个插件覆盖什么领域。 |
| `guide` | 指南文件的相对路径，必须是 `.md`。 |
| `commands` | 可选，1～16 个[程序定义](#程序)文件，每个程序一个 `.json` 文件。 |

## 模型如何使用插件

会话启动时，Flint 在固定的系统提示之后列出已加载插件的名称、版本、`summary`、指南路径和提供的程序，`run_command` 则列出每个程序和它的 `description`。一个会话内这段内容保持不变，因此不影响 prompt cache。

模型处理某个插件领域的问题时，先用 `read_file` 读指南，再按指南操作。指南是用户安装的参考资料，模型遵循其中的流程；指南不能越过 Flint 的规则和审批。

指南写给模型看，是从平台文档中**提炼**出的一份自包含总结：说清做什么事用哪个程序和哪些参数，读结果中的哪些字段，以及修改时的格式和边界。内容较多时可以拆出几个 `.md` 文件放在插件里，在指南中用相对于指南目录的路径提及，模型会按需读取。

指南的每个段落和列表项写在一行里，不要手动换行。模型按行读取和搜索文件：跨行的短语搜不到，搜到时也只显示这一项在该行的部分。

## 程序

一个程序定义写明一个程序、它的哪些调用无需审批，以及运行时 Flint 要留意什么：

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

| 字段 | 含义 |
|---|---|
| `version` | 格式版本，当前为 `1`。 |
| `executor` | 模型使用的程序名，例如 `kubectl`。Flint 运行 PATH 中同名的原生 `.exe`。`azure` 和 `files` 是保留名称。 |
| `description` | 可选，一行 1～200 个字符，说明这是什么程序，在 `run_command` 中显示在程序名旁边给模型看。怎样使用它写在指南里。 |
| `environment` | 可选，最多 16 个决定程序作用对象的环境变量，例如它的配置文件。审批时会显示这些变量的值，它们是批准的一部分（见[审批](ToolPermissions.md#审批)），也会记入轨迹，因此像凭据的名称（例如 `GITHUB_TOKEN`）会被拒绝。 |
| `sign_in_prompt` | 可选，程序可能打印的交互式登录提示的正则表达式，Flint 据此提供登录（见[交互式登录](ToolPermissions.md#交互式登录)）。 |
| `rules` | 只读规则：无需审批的调用。列表为空时，每次调用都需要审批。 |

规则按命令结构匹配：`command` 中的词在开头，之后的选项可以换顺序，也可以写成 `--name=value`；每个参数值都要满足规则，出现未登记或重复的选项、缺少必填选项时不匹配。`values` 限定固定值，`pattern` 用首尾锚定的正则表达式检查可变值，`switch: true` 表示不带值的开关；位置参数由 `positionals.max` 和 `positionals.pattern` 限定。每条规则都标明 `read_only: true`，并且至少允许一个参数，因为每次调用至少有一个参数。一次调用要整体匹配一条规则，所以 `get pods,services` 既不匹配 `get pods` 规则，也不匹配 `get services` 规则。

**哪些调用无需审批由插件决定。** Flint 检查定义的格式，不判断规则放行的内容：如果一条规则匹配到会修改状态的调用，这个调用也会不经询问直接执行。只为从不修改任何东西的调用写规则，并给每个选项写固定值或范围很窄的正则。会运行其他程序、读取本地文件、改变目标或身份、写文件的选项不要放进规则，例如 kubectl 的 `--raw`、`--kubeconfig`、`--server`、`--token`、`--as`。审查一个插件的规则，就是审查 Flint 可以不经询问做哪些事。

**Flint 自己定义的程序。** Flint 也可以用同样的格式在 `tools/commands/` 中定义程序，目前没有定义任何程序。插件定义了同名程序时，插件的定义整体替换 Flint 的定义。几个插件定义同一个程序时，它们共用这个程序，各自补充规则、环境变量和登录提示，程序的说明取按名称排在最前、写了 `description` 的插件。`/status` 显示每个程序的定义来自哪里。

## 校验

`-ValidateSetup` 和 `-Setup` 都会完整校验配置文件夹中的每个插件，Flint 每次启动加载插件时也会再次校验。发现的问题一次性全部列出。

- **清单**：字段齐全、类型正确，不允许未知字段；引用的文件存在于插件内，路径不含 `.` 或 `..`。
- **文件**：只允许 `.md`、`.json`、`.txt`；不允许符号链接、junction 以及 `.env`、`.git`、私钥等受保护的名称；单个文件不超过 1 MiB，总量不超过 16 MiB，最多 2,000 个文件；插件内相对路径不超过 120 个字符。
- **程序**：每个定义符合上面的格式，程序名和变量名有效，正则首尾锚定，规则都标明只读；一个插件对每个程序只定义一次。

启动时校验失败的插件不会加载，Flint 照常启动，启动界面提示哪个插件被跳过，`/status` 显示具体原因。

## 维护插件

指南从平台文档提炼而来。依据的原始文档列在团队仓库中，例如[配置文件夹](Setup.md#配置文件夹)的 README，方便维护者在文档更新后核对指南。不要把这些出处写进指南：模型打不开它们。

发布新版本前，更新指南或程序定义，提升 `version`，用 `-ValidateSetup` 校验配置文件夹（见[维护配置文件夹](Setup.md#维护配置文件夹)），再提交到团队仓库。
