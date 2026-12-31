# 天枢 Team · macOS 终端与 Kubernetes 工作台

同事在桌面上选择环境，Agent 通过 `tianshu` 按名称调用同一个环境。两端读取一份本机 JSON。团队可以约定相同的环境名和 SSH 别名，每个人使用自己的账户和登录方式。

![天枢 Team 工作台。预览使用本地模拟数据。](Artwork/Workspace.png)

## 下载安装

**[下载 macOS 通用安装包（DMG）](https://github.com/duyaota-ctrl/tianshu-team/releases/latest/download/Tianshu-Team-universal.dmg)** · [版本说明与校验值](https://github.com/duyaota-ctrl/tianshu-team/releases/latest)

支持 macOS 13 及以上，Apple 芯片和 Intel Mac 使用同一个安装包。无需安装 Xcode 或 Swift。

1. 下载 DMG，双击打开，把「天枢 Team」拖入 Applications 文件夹。
2. 推出磁盘映像，从「应用程序」打开「天枢 Team」。
3. 点击「添加第一个环境」，填写自己的 SSH 别名。项目不附带主机凭据。

当前版本使用本地签名，未经 Apple 公证。首次打开时，macOS 可能提示无法验证开发者。请先核对下载来源和校验值，确认可信后参考 [Apple 的说明](https://support.apple.com/zh-cn/102445) 在「系统设置 → 隐私与安全性」确认。若提示文件损坏、包含恶意软件或校验失败，请停止安装。

如需核验，下载同一版本的 DMG 和 `.dmg.sha256` 文件，在两者所在的目录执行下列命令。结果应显示 `OK`。

```sh
shasum -a 256 -c Tianshu-Team-universal.dmg.sha256
```

安装包内也有命令行工具。按默认位置安装后，在终端运行 `"/Applications/天枢 Team.app/Contents/MacOS/tianshu" list --json` 即可列出本机的环境。

## 从源码构建

构建目标为 macOS 13 及以上，需 Swift 6 工具链和 macOS SDK。首次构建需要从 GitHub 获取 Package.resolved 锁定的依赖。请在解压后的项目根目录执行。

```sh
swift --version
./Scripts/build.sh
TIANSHU_CONFIG="$PWD/Examples/environments.example.json" ./dist/tianshu validate
TIANSHU_CONFIG="$PWD/Examples/environments.example.json" ./dist/tianshu list --json
open "dist/天枢 Team.app"
```

前两条命令应显示工具链版本和构建结果。后两条命令在本地校验并列出两个虚构环境，不发起 SSH 连接。示例仅在对应命令中生效。首次打开应用应看到「添加第一个环境」。

构建脚本会在本项目的 `dist/` 中更新应用和命令行，使用本机临时签名。没有 Developer ID 签名或公证。每位同事在自己的 Mac 上构建，保留整个应用包。应用可移到个人的「应用程序」目录。若移动了应用，原目录的 `dist/tianshu` 符号链接就会失效，命令行仍在应用的 `Contents/MacOS/tianshu` 中。

## 配置自己的第一个环境

1. 确认你有该主机的访问权限。选用个人 `~/.ssh/config` 中已有的 Host 别名，例如 `team-dev`。[SSH 格式示例](Examples/ssh_config.example) 里的域名和用户仅作占位。主机、端口、账户、认证、跳板和连接复用按团队允许的方式在 OpenSSH 中设置。
2. 先用系统终端验证自己的 SSH 配置。首次连接须通过可信渠道核对服务器指纹。遇到指纹不一致时请停下核对。工作台和命令行使用非交互认证，交互登录可在应用中按 ⌘T 打开终端完成。若个人配置没有连接复用，交互终端的登录不会自动授权另一个连接。
3. 点「添加环境」，填写环境名、SSH 别名和分组。需要远端 Kubernetes 时，勾选「使用远程 kubectl」，填写命名空间和可选的远端 kubeconfig 绝对路径。点「保存」后选择对应环境连接。连接检查显示主机名或 kubectl 上下文，具体资源权限以实际查询为准。
4. 打开另一个本机终端运行 `./dist/tianshu list --json`，应能看到刚添加的名称。也可以用 [JSON 示例](Examples/environments.example.json) 作为自己配置的起点。不要直接覆盖已有配置。

默认文件为 `~/.config/tianshu-team/environments.json`，可用环境变量 `TIANSHU_CONFIG` 为单个进程指定文件。Finder 启动的应用使用默认路径。每个环境只接受下列字段。

| 字段 | 含义 |
| --- | --- |
| name | 必填，唯一的环境名，也是命令行参数 |
| host | 必填，个人 SSH 别名或主机名。不要带用户名和端口 |
| group | 可选，侧栏分组 |
| kubectl | 布尔值，默认 false |
| namespace | 开启 kubectl 后可填写，留空使用远端默认值 |
| kubeconfig | 开启 kubectl 后可填写远端绝对路径，留空使用远端默认配置 |

共享前只分发源码和虚构示例。个人环境、真实主机、凭据、命令记录和集群配置留在本机或授权的远端。程序不读取其他应用的钥匙串，也不接受 JSON 中的密码、密钥或额外 SSH 参数。配置文件有效时会自动刷新，目标发生变化的环境不会继承旧目标的命令草稿。已经打开的 SSH 标签仍连接到原目标。

## 常用操作

- 工作台中选择 kubectl 模式，输入 `get pods -o yaml`。命令完成后显示高亮和行号。行首箭头折叠区块，YAML 菜单可跳转字段。⇧⌘F 在完整输出中查找，「复制全部」包括折叠内容。
- ⌘T 新开 SSH 终端，⌃Tab 切换，⌘1 回到工作台，⌘W 关闭当前终端。每个标签有独立 Shell 和滚动记录。工作台会按环境记住当前目录。退出后不恢复临时命令和会话。
- 在新开的 Bash 或 Zsh 终端输入 `kubectl --kubec` 后按 Tab 补全参数。若当前目录有 `demo-config`，输入 `kubectl --kubeconfig=dem` 后按 Tab 补全文件名。工作台也支持等号和空格两种写法。多个候选时可继续输入几个字符缩小范围。
- ⌘F 查找环境。拖动分组或组内条目排序。右键环境可移动或删除。
- 普通工作台命令等待约 35 秒。取消或超时只会停止本地等待，远端任务可能仍在运行，请核实后再决定是否重试。交互式或长时间任务建议使用终端标签。

### 终端补全如何工作

新终端优先沿用远端已有的补全规则，否则尝试在当前会话加载远端 `kubectl completion`。Bash 缺少 bash-completion 时仍可补常用参数和文件名。资源名补全可能查询集群，结果取决于远端 kubectl 版本、连接和当前账户权限。

天枢不改写远端启动文件。Zsh 会在远端私有临时目录创建启动脚本，读取时即清理。自定义提示符或启动脚本可能阻止自动加载。SSH 别名配置了 `RemoteCommand` 时沿用原命令。按住 ⌥ 点击「新建终端」也可使用原始 SSH 登录方式。

## 给 Agent 使用

先阅读 [命令行调用说明](AGENT-USAGE.md)。使用前明确目标、授权范围和命令。示例中的名称需要换成本机已配置且获准访问的环境。

```sh
./dist/tianshu list --json
./dist/tianshu check dev-apps
./dist/tianshu kube dev-apps -- get pods -o wide
./dist/tianshu exec dev-shell -- hostname
```

命令行执行权限来自该用户的 SSH 和 Kubernetes 身份。此工具能运行修改命令，没有额外的只读沙箱。要把 Agent 限制在只读范围，请为它提供已有的只读账户和相应集群权限。

## 开发与验证

```sh
./Scripts/test.sh
```

脚本先构建应用并校验签名，再使用临时环境文件和本地 Shell 测试。AppKit 测试需要已经登录的 macOS 图形会话。测试覆盖配置校验、参数引用、空列表、最后一项删除、异常写入、YAML 折叠、Bash 和 Zsh 的 Tab 补全、标签隔离和窄窗口。加入 `--preview` 可以用模拟数据重新生成上面的截图。

`Sources/TianshuCore` 管理配置、参数和目标选择，`Sources/CLI` 提供命令行，`Sources/Desktop` 包含原生 AppKit 工作台、终端、输出和侧栏。终端使用 [SwiftTerm 1.20.0](https://github.com/migueldeicaza/SwiftTerm/tree/v1.20.0)，随附 [第三方许可](ThirdParty/SwiftTerm-LICENSE.txt)。图标源图与生成提示词在 `Artwork/`。

## 打包与发布

在已登录 macOS 图形会话的构建机上执行 `./Scripts/dmg.sh`，脚本会编译两种架构、制作磁盘映像、验证签名并启动复制出的应用。校验通过后，安装包和 SHA-256 文件位于 `dist/`。

[GitHub Actions](https://github.com/duyaota-ctrl/tianshu-team/actions/workflows/macos.yml) 在向 `main` 推送、向 `main` 提交 PR 或手动运行时进行构建和验证，测试包保留 7 天。Apple 芯片和 Intel 两台构建机验证同一份 DMG。

发布正式版时，维护者先在 `Artwork/Info.plist` 更新 `CFBundleShortVersionString` 和递增的 `CFBundleVersion`，合入 `main` 并等待测试通过。在该提交上创建并推送新的 `v主版本.次版本.修订号` 标签。只有推送与应用版本一致的标签、且两种架构验证通过，才会自动发布 GitHub Release。已有发行版不会被覆盖。

## 参与开发和许可

当前版本聚焦 SSH、远程 kubectl 和 Agent 命令行。项目不附带任何可登录的环境。欢迎通过 Issue 和 Pull Request 一起改进。提交前请运行 `./Scripts/test.sh`，复现问题请使用虚构主机、模拟数据和脱敏截图。

本项目采用 [MIT 许可证](LICENSE)，署名为 Tianshu Team contributors。第三方组件保留各自的许可和版权声明。
