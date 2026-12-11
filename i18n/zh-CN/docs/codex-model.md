# 使用 Codex 模型运行 AI 测试

这个分支把现有的 Claude Code 工具循环接到 Codex 桌面版当前使用的模型上，
默认模型是 `gpt-6.1-sol`。

Claude Code 在这里只是本地智能体执行器：它调用截图、无障碍树、点按、滑动和
输入工具，执行 `--allowedTools` 白名单，并返回 JSON 轮次信息。模型提供方不是
Anthropic。`scripts/codex_router.sh` 在本机回环地址提供一个
Anthropic 兼容接口，再把请求转换成 Codex 的 OpenAI 兼容 chat-completions
请求。因此不需要 Anthropic 订阅或 API Key。

## 凭据边界

路由器读取三个值：

- `CODEX_CHAT_COMPLETIONS_URL`：模型服务的完整接口地址。
- `CODEX_API_KEY`：调用该服务的凭据。
- `CODEX_MODEL`：当前使用 `gpt-6.1-sol`。

路由器生成权限为 `0600` 的临时配置。上游凭据只进入这个配置和路由器进程；
智能体只拿到一个临时生成的本机回环密钥。这个临时密钥通过 `$GITHUB_ENV`
提供给后续步骤。在自托管运行器上，智能体执行结束后会停止路由器。

路由器固定使用 `reasoning_effort=medium`，并预留至少 4096 个完成 token。
服务端不受限的推理模式可能在一张图片到达后耗完较小的 token 预算，最终不返回
可见文本。可以用 `CODEX_REASONING_EFFORT` 覆盖为 `minimal`、`low`、`medium`
或 `high`，但修改后必须重新验证截图识别。

不要把任何凭据写进工作流、仓库文件、命令行参数或公开的工作流输入。

## 网络条件

当前模型主机位于公司内网。GitHub 托管运行器无法解析或访问它。实际运行时需要：

1. 位于可访问模型服务网络中的 Android、iOS 和 Web 自托管运行器；或
2. 一个经过批准的、GitHub 托管运行器可访问的安全代理。

Android 和 Web 应使用 Linux 自托管运行器，因为工作流依赖 Linux 模拟器、
`apt`、`systemctl` 和防火墙配置。iOS 应使用已安装对应模拟器运行时的 macOS
自托管运行器。给运行器设置稳定标签，再分别填入 `android_runner`、
`ios_runner` 和 `web_runner`。

## 把凭据留在自托管运行器上

在每个执行智能体任务的机器上创建私有环境文件：

```bash
install -d -m 700 "$HOME/.mobile-agent-testers"
$EDITOR "$HOME/.mobile-agent-testers/codex.env"
chmod 600 "$HOME/.mobile-agent-testers/codex.env"
```

文件内容由 Codex 管理员提供：

```dotenv
CODEX_CHAT_COMPLETIONS_URL=https://internal.example/v1/chat/completions
CODEX_API_KEY=replace-with-the-real-credential
CODEX_MODEL=gpt-6.1-sol
```

其中 URL 只是示例占位符。如果文件可被同组用户或其他用户读取，路由器会拒绝
启动。路由器不会打印凭据。

## 使用 GitHub 仓库 Secret

只有模型服务能从所选运行器访问，并且凭据所有者明确同意上传到 GitHub 时，
才使用仓库 Secret：

```bash
gh secret set CODEX_CHAT_COMPLETIONS_URL
gh secret set CODEX_API_KEY
```

模型名来自公开的 `model` 工作流输入，因此不需要 `CODEX_MODEL` Secret。这样能
避免路由器和智能体悄悄使用不同模型。

## 启动流水线

先在不询问 Anthropic 凭据的情况下设置结果加密：

```bash
./setup.sh --codex
```

然后用自托管运行器标签启动演示：

```bash
gh workflow run agent-testers.yml \
  -f model_provider=codex \
  -f model=gpt-6.1-sol \
  -f android_runner=你的-linux-运行器标签 \
  -f ios_runner=你的-macos-运行器标签 \
  -f web_runner=你的-linux-运行器标签
```

查看运行并下载、解密报告：

```bash
gh run watch
bash scripts/collect.sh "$(gh run list --workflow agent-testers.yml -L 1 --json databaseId -q '.[0].databaseId')"
```

只测网站时，还要填写 `web_personas` 和 `web_url`，并把 Android、iOS 的
persona 输入设为 `none`。

## 验证

离线测试会检查路由器凭据边界和初始化模式：

```bash
python3 -m unittest tests.test_codex_router tests.test_setup -v
```

一次真实运行还必须确认四点：

1. 路由器只监听 `127.0.0.1`。
2. 普通文本提示能得到模型回复。
3. 模型能接收图片消息，因为移动测试依赖截图。
4. 模型能调用 `pwd` 一类工具并收到工具结果。
