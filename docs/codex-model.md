# Use the Codex model with agent-testers

This fork runs the existing Claude Code tool loop on the Codex model used by
the Codex desktop app. The default model is `gpt-6.1-sol`.

Claude Code is the local agent harness: it calls screenshot, accessibility,
tap, swipe, and typing tools, enforces `--allowedTools`, and returns the JSON
turn metadata. It is not the model provider. `scripts/codex_router.sh` exposes
an Anthropic-compatible loopback endpoint and translates requests to the Codex
OpenAI-compatible chat-completions endpoint. No Anthropic subscription or API
key is needed.

## Credential boundary

The router reads these values:

- `CODEX_CHAT_COMPLETIONS_URL`: the provider URL, including the endpoint path.
- `CODEX_API_KEY`: the provider credential.
- `CODEX_MODEL`: `gpt-6.1-sol` for this Codex installation.

It writes a temporary router config with mode `0600`. The model credential
stays in that config and the router process. The agent receives an ephemeral
loopback key instead; that key is added to `$GITHUB_ENV` for the next steps.
The router stops after the agent step on self-hosted runners.

The router pins `reasoning_effort=medium` and reserves at least 4,096 completion
tokens. The provider's unrestricted reasoning mode can spend an entire small
completion budget on hidden reasoning after an image arrives, returning no
visible text. `CODEX_REASONING_EFFORT` may override this with `minimal`, `low`,
`medium`, or `high`, but screenshot recognition must be rechecked after changing
it.

Do not put any credential in a workflow, repository file, command-line
argument, or public workflow input.

## Network requirement

The current provider host is on the internal corporate network. GitHub-hosted
runners cannot resolve or reach it. A run therefore needs:

1. Self-hosted Android, iOS, and web runners on a network that can reach the
   provider; or
2. an approved secure proxy reachable from GitHub-hosted runners.

For Android and web, use Linux self-hosted runners because the workflow uses
the Linux emulator, `apt`, `systemctl`, and firewall setup. For iOS, use a macOS
self-hosted runner with the required Simulator runtime. Give each runner a
stable label and pass those labels as `android_runner`, `ios_runner`, and
`web_runner`.

## Keep the credential on a self-hosted runner

On every machine that runs an agent job, create a private environment file:

```bash
install -d -m 700 "$HOME/.mobile-agent-testers"
$EDITOR "$HOME/.mobile-agent-testers/codex.env"
chmod 600 "$HOME/.mobile-agent-testers/codex.env"
```

The file has exactly these keys and values supplied by the Codex administrator:

```dotenv
CODEX_CHAT_COMPLETIONS_URL=https://internal.example/v1/chat/completions
CODEX_API_KEY=replace-with-the-real-credential
CODEX_MODEL=gpt-6.1-sol
```

The example URL is a placeholder. The router refuses an env file readable by
the group or other users. It never prints the credential.

## GitHub repository secrets

Use repository secrets only if the provider is reachable from the selected
runner and its owner has approved storing the credential in GitHub:

```bash
gh secret set CODEX_CHAT_COMPLETIONS_URL
gh secret set CODEX_API_KEY
```

The model name comes from the public `model` workflow input, so there is no
`CODEX_MODEL` secret. This prevents the router and agent from silently using
different model names.

## Start a run

First set up encrypted result storage without the Anthropic prompt:

```bash
./setup.sh --codex
```

Then start the demo with your self-hosted labels:

```bash
gh workflow run agent-testers.yml \
  -f model_provider=codex \
  -f model=gpt-6.1-sol \
  -f android_runner=your-linux-runner-label \
  -f ios_runner=your-macos-runner-label \
  -f web_runner=your-linux-runner-label
```

Follow the run and collect the encrypted reports:

```bash
gh run watch
bash scripts/collect.sh "$(gh run list --workflow agent-testers.yml -L 1 --json databaseId -q '.[0].databaseId')"
```

A web-only run also needs `web_personas` and `web_url`, with the Android and
iOS persona inputs set to `none`.

## Verification

The offline suite checks the router boundary and setup mode:

```bash
python3 -m unittest tests.test_codex_router tests.test_setup -v
```

A live run must also confirm four things:

1. The router is healthy only on `127.0.0.1`.
2. A plain agent prompt returns a response.
3. An image message is accepted by the provider, since mobile testing depends
   on screenshots.
4. A tool call such as `pwd` executes and returns to the model.
