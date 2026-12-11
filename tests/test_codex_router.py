import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
WORKFLOW = (ROOT / ".github/workflows/agent-testers.yml").read_text(encoding="utf-8")


class CodexRouter(unittest.TestCase):
    def test_workflow_has_one_model_source_and_does_not_call_anthropic_in_codex_mode(self):
        self.assertIn("model_provider:", WORKFLOW)
        self.assertIn("CODEX_MODEL: ${{ inputs.model }}", WORKFLOW)
        self.assertNotIn("secrets.CODEX_MODEL", WORKFLOW)
        self.assertNotIn("ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}", WORKFLOW)
        self.assertEqual(WORKFLOW.count("name: Stop Codex model router"), 3)

    def test_upstream_key_stays_in_config_while_agent_gets_a_router_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            bin_dir = work / "bin"
            bin_dir.mkdir()
            fake_ccr = bin_dir / "ccr"
            fake_ccr.write_text(
                "#!/bin/sh\ncase \"$1\" in stop|status|start) exit 0;; esac\nexit 1\n"
            )
            fake_curl = bin_dir / "curl"
            fake_curl.write_text("#!/bin/sh\nexit 0\n")
            fake_ccr.chmod(0o755)
            fake_curl.chmod(0o755)

            github_env = work / "github-env"
            router_home = work / "router-home"
            env = {
                "PATH": f"{bin_dir}:{os.environ['PATH']}",
                "GITHUB_ENV": str(github_env),
                "CODEX_CHAT_COMPLETIONS_URL": "https://models.example/v1",
                "CODEX_API_KEY": "corporate-secret",
                "CODEX_MODEL": "gpt-6.1-sol",
                "CCR_PORT": "34567",
            }
            proc = subprocess.run(
                ["bash", "scripts/codex_router.sh", str(router_home)],
                cwd=ROOT,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)

            values = {}
            for line in github_env.read_text().splitlines():
                key, value = line.split("=", 1)
                values[key] = value
            self.assertEqual(values["MODEL"], "gpt-6.1-sol")
            self.assertEqual(values["ANTHROPIC_BASE_URL"], "http://127.0.0.1:34567")
            self.assertNotEqual(values["ANTHROPIC_AUTH_TOKEN"], "corporate-secret")
            self.assertNotIn("corporate-secret", github_env.read_text())

            config_path = router_home / ".claude-code-router" / "config.json"
            config = json.loads(config_path.read_text())
            provider = config["Providers"][0]
            self.assertEqual(provider["api_key"], "corporate-secret")
            self.assertEqual(provider["api_base_url"], "https://models.example/v1/chat/completions")
            self.assertEqual(provider["models"], ["gpt-6.1-sol"])
            self.assertEqual(provider["transformer"], {"use": ["codex-model"]})
            self.assertEqual(config["Router"]["default"], "codex,gpt-6.1-sol")
            self.assertEqual(config["transformers"][0]["options"]["reasoning_effort"], "medium")
            self.assertEqual(config["transformers"][0]["options"]["min_max_tokens"], 4096)
            self.assertEqual(config_path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(values["CODEX_ROUTER_ACTIVE"], "1")

    def test_self_hosted_runner_can_keep_the_credential_in_a_private_env_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            bin_dir = work / "bin"
            bin_dir.mkdir()
            fake_ccr = bin_dir / "ccr"
            fake_ccr.write_text(
                "#!/bin/sh\ncase \"$1\" in stop|status|start) exit 0;; esac\nexit 1\n"
            )
            fake_curl = bin_dir / "curl"
            fake_curl.write_text("#!/bin/sh\nexit 0\n")
            fake_ccr.chmod(0o755)
            fake_curl.chmod(0o755)

            env_file = work / "codex.env"
            env_file.write_text(
                "CODEX_CHAT_COMPLETIONS_URL=https://models.example/v1/chat/completions\n"
                "CODEX_API_KEY=runner-local-secret\n"
                "CODEX_MODEL=gpt-6.1-sol\n"
            )
            env_file.chmod(0o600)
            github_env = work / "github-env"
            router_home = work / "router-home"
            env = {
                "PATH": f"{bin_dir}:{os.environ['PATH']}",
                "GITHUB_ENV": str(github_env),
                "CODEX_ENV_FILE": str(env_file),
                "CCR_PORT": "34567",
            }
            proc = subprocess.run(
                ["bash", "scripts/codex_router.sh", str(router_home)],
                cwd=ROOT,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertNotIn("runner-local-secret", github_env.read_text())
            config_path = router_home / ".claude-code-router" / "config.json"
            config = json.loads(config_path.read_text())
            self.assertEqual(config["Providers"][0]["api_key"], "runner-local-secret")

    def test_self_hosted_env_file_must_not_be_readable_by_others(self):
        with tempfile.TemporaryDirectory() as tmp:
            env_file = Path(tmp) / "codex.env"
            env_file.write_text("CODEX_API_KEY=secret\n")
            env_file.chmod(0o644)
            proc = subprocess.run(
                ["bash", "scripts/codex_router.sh", str(Path(tmp) / "router-home")],
                cwd=ROOT,
                env={"PATH": os.environ["PATH"], "CODEX_ENV_FILE": str(env_file)},
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("readable by group or others", proc.stderr)


if __name__ == "__main__":
    unittest.main()
