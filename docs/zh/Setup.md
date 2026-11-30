# 配置

Flint 从 `agent.ps1` 旁边的 `flint.ini` 读取模型配置。一个人使用时，可以照着 `flint.example.ini` 手动填写。同一个团队的成员通常使用同一个模型和同一组[插件](Plugins.md)，团队可以把这些共享内容放进内部仓库的一个**配置文件夹**，成员运行一条 `-Setup` 命令，Flint 就会生成本机的 `flint.ini`，并装好团队的插件。API key 不放进共享文件夹，也不在终端输入：`-Setup` 在 `flint.ini` 中留出空的 `api_key`，由每个人自己填入。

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

- `endpoint`：Microsoft Foundry Responses 接口的完整 HTTPS 地址，以 `/openai/v1/responses` 结尾。
- `deployment`：模型的部署名。
- `context_window`：这个部署的上下文窗口，单位是 token，包括请求和回答，以模型的规格为准。Flint 按它限制每次请求的大小，见[上下文预算](Sessions.md#上下文预算)。
- `reasoning_effort`：推理强度，可选 `none`、`low`、`medium`、`high`、`xhigh` 或 `max`。强度越高，模型回答前思考得越久。可用的值取决于模型部署，部署不支持时，模型服务的报错会列出它支持的值。
- `api_key`：API key。
- `api_key_help`：可选，写明去哪里取 key。`api_key` 为空或被模型拒绝（通常是 key 已轮换）时，Flint 显示它。

Flint 只读取这个文件，不读取环境变量。

## 配置文件夹

```
Flint/                      配置文件夹，名字任意
  flint.ini                 共享配置（必需），不含 api_key
  README.md                 可选，给维护者看的说明
  Plugins/                  可选，每个子文件夹是一个插件
    Example/
      plugin.json
      guide.md
      permissions/kubectl.json
```

共享的 `flint.ini` 与上面的格式相同，只是不写 `api_key`。`Plugins/` 下的每个子文件夹是一个插件，文件夹名与插件的 `name` 相同。

## 运行 -Setup

`-Setup` 接受三种来源，运行前不需要 `flint.ini`：

```powershell
# An Azure DevOps folder URL, copied from the folder view in the browser.
powershell.exe -NoProfile -File .\agent.ps1 -Setup 'https://dev.azure.com/contoso/Project/_git/Repo?path=/team/flint'

# A downloaded .zip, or a local folder.
powershell.exe -NoProfile -File .\agent.ps1 -Setup 'C:\Downloads\flint.zip'
powershell.exe -NoProfile -File .\agent.ps1 -Setup 'C:\src\Repo\team\flint'
```

Flint 先完整校验配置文件夹，发现问题就列出全部原因并停止，本机不做任何改动。校验通过后，Flint 把插件同步到 Flint 目录下的 `plugins/`，团队已经移除的插件也从本机删除；再生成 `flint.ini`：本机已经填好的 `api_key` 和 `reasoning_effort` 保留，模型部署（`endpoint`、`deployment`、`context_window`）总是与团队一致。`api_key` 为空时，Flint 最后提示去哪里取 key、粘贴到哪里。

团队更新了模型或插件后，重新运行同一条命令即可同步，之后启动的 Flint，包括用 `-Resume` 恢复的会话，都使用新的配置和插件。key 轮换时，直接编辑 `flint.ini` 中的 `api_key`。

使用 Azure DevOps URL 时，在网页上切换到目标分支或标签，打开配置文件夹，即 `flint.ini` 所在的目录，直接复制地址栏。Flint 用 PATH 中的 `git` 只下载这个文件夹，认证沿用 Git Credential Manager 的登录。下载遇到问题时，也可以在网页上用 "Download as Zip" 下载这个文件夹，把 zip 传给 `-Setup`。

## 维护配置文件夹

发布前修改 `flint.ini` 或插件；插件内容有变化时，提升该插件的 `version`。然后校验整个文件夹，再提交到团队仓库：

```powershell
powershell.exe -NoProfile -File .\agent.ps1 -ValidateSetup .\path\to\setup
```
