# Hermes AI Agent & Harness — Debian 13 (Trixie)

An end-to-end guide and automated setup for deploying the **Hermes AI Agent / Harness** (by [Nous Research](https://github.com/NousResearch/hermes-agent)) on **Debian 13 (Trixie)**.

---

## Table of Contents

- [Overview](#overview)
- [Prerequisites & System Requirements](#prerequisites--system-requirements)
- [Installation](#installation)
  - [Automated Installation (Recommended)](#automated-installation-recommended)
  - [Script Options & CLI Flags](#script-options--cli-flags)
  - [Manual Installation Steps](#manual-installation-steps)
- [Post-Installation & Verification](#post-installation--verification)
- [Configuration](#configuration)
  - [1. Configuration Wizard](#1-configuration-wizard)
  - [2. Model Providers & API Keys](#2-model-providers--api-keys)
  - [3. Configuration File (`config.yaml`)](#3-configuration-file-configyaml)
  - [4. Messaging Gateway (Telegram, Discord, Slack)](#4-messaging-gateway-telegram-discord-slack)
  - [5. Skills & Tool Extensions](#5-skills--tool-extensions)
- [Usage & Next Steps](#usage--next-steps)
- [Troubleshooting](#troubleshooting)
- [Updating & Maintenance](#updating--maintenance)

---

## Overview

Hermes is an open-source autonomous agent harness designed for continuous, long-running agentic tasks. Key capabilities include:

- **Self-Evolving Skills**: Automatically generates and refines custom skills based on past tasks and feedback.
- **Persistent State & Memory**: Keeps long-term context, user preferences, and sessions across executions.
- **Provider Agnostic**: Supports over 30 LLM providers (Nous Portal, OpenRouter, Anthropic, OpenAI, Groq, Ollama, vLLM, and any OpenAI-compatible endpoint).
- **Multi-Platform Gateway**: Deployable as an interactive CLI or integrated with messaging platforms like Telegram, Discord, and Slack.

---

## Prerequisites & System Requirements

- **Operating System**: Debian 13 (Trixie) or Debian-compatible derivative (x86_64 or aarch64 / arm64).
- **Permissions**: A user account with `sudo` privileges (required for installing APT build dependencies).
- **Hardware Recommendations**:
  - Minimum: 2 CPU cores, 2 GB RAM, 5 GB available disk space.
  - Recommended: 4+ CPU cores, 8+ GB RAM (especially if using Playwright browser automation or local models).

---

## Installation

### Automated Installation (Recommended)

Use the provided [`install_hermes_debian13.sh`](install_hermes_debian13.sh) script, which automatically resolves APT dependencies, installs build toolchains, configures `uv`, clones Hermes, and sets up your environment:

```bash
# 1. Ensure execution permissions
chmod +x install_hermes_debian13.sh

# 2. Run the installer
./install_hermes_debian13.sh
```

### Script Options & CLI Flags

You can customize the automated installation by passing flags:

| Flag | Description |
| :--- | :--- |
| `--portal` | Automatically starts `hermes setup --portal` for one-click Nous Portal configuration |
| `--skip-browser` | Skips Playwright / Chromium download (useful for headless servers / lightweight installs) |
| `--skip-setup` | Completes file installation without launching the interactive configuration wizard |
| `--non-interactive` | Runs fully non-interactively (ideal for Docker, CI/CD, and automated deployment) |
| `--branch <name>` | Checks out a specific Git branch (defaults to `main`) |
| `-h, --help` | Displays the help message and available options |

**Examples:**

```bash
# Headless installation without browser automation
./install_hermes_debian13.sh --skip-browser --skip-setup

# Install and launch setup via Nous Portal
./install_hermes_debian13.sh --portal
```

---

### Manual Installation Steps

If you prefer to perform the installation steps manually:

```bash
# 1. Update APT repositories and install system dependencies
sudo apt-get update -y
sudo apt-get install -y --no-install-recommends \
    curl wget git ca-certificates gnupg xz-utils tar \
    build-essential python3 python3-dev python3-venv python3-pip \
    libffi-dev libssl-dev pkg-config ripgrep ffmpeg jq

# 2. Run the official Hermes Agent bootstrap installer
curl -fsSL https://hermes-agent.nousresearch.com/install.sh | bash

# 3. Add Hermes to your PATH
export PATH="$HOME/.local/bin:$PATH"
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
```

---

## Post-Installation & Verification

1. **Reload your shell profile**:
   ```bash
   source ~/.bashrc
   ```

2. **Verify installation and environment health**:
   ```bash
   hermes doctor
   ```
   *This checks Python version, dependencies, Node.js, search tools (`ripgrep`), and external connectivity.*

3. **Check version**:
   ```bash
   hermes --version
   ```

---

## Configuration

Hermes stores configuration, sessions, logs, and skills in `~/.hermes/`.

### 1. Configuration Wizard

Run the interactive setup tool to configure your preferred LLM provider, default model, and API keys:

```bash
hermes setup
```

To configure via the web-based Nous Portal:
```bash
hermes setup --portal
```

---

### 2. Model Providers & API Keys

You can set provider API keys either interactively via `hermes setup` or by exporting environment variables in your `~/.bashrc`:

```bash
# Nous Portal / OpenRouter
export OPENROUTER_API_KEY="your-openrouter-key"

# OpenAI
export OPENAI_API_KEY="your-openai-key"

# Anthropic
export ANTHROPIC_API_KEY="your-anthropic-key"

# Groq
export GROQ_API_KEY="your-groq-key"
```

#### Using Local Models (Ollama / vLLM / llama.cpp)
Hermes can connect to local OpenAI-compatible endpoints:
- Base URL: `http://localhost:11434/v1` (Ollama) or `http://localhost:8000/v1` (vLLM)
- Model: Specify your local model name (e.g. `nous-hermes2`, `llama3.1`, `qwen2.5-coder`).

---

### 3. Configuration File (`config.yaml`)

You can directly edit `~/.hermes/config.yaml` to customize behavior:

```yaml
# Example ~/.hermes/config.yaml
model:
  provider: "openrouter"
  name: "nousresearch/hermes-3-llama-3.1-405b"
  temperature: 0.7
  max_tokens: 4096

agent:
  system_prompt_extra: "You are a specialized software engineering assistant."
  enable_skills: true
  auto_learn_skills: true

tools:
  browser:
    enabled: true
    headless: true
  terminal:
    timeout_seconds: 60
  file_search:
    use_ripgrep: true

storage:
  data_dir: "~/.hermes/data"
  log_level: "INFO"
```

---

### 4. Messaging Gateway (Telegram, Discord, Slack)

Hermes can be deployed as an autonomous assistant across messaging platforms.

1. **Configure credentials**:
   ```bash
   hermes config set telegram.bot_token "YOUR_TELEGRAM_BOT_TOKEN"
   hermes config set discord.bot_token "YOUR_DISCORD_BOT_TOKEN"
   ```

2. **Start the gateway service**:
   ```bash
   hermes gateway
   ```

3. *(Optional)* **Run as a systemd user service**:
   ```bash
   mkdir -p ~/.config/systemd/user/
   cat <<EOF > ~/.config/systemd/user/hermes-gateway.service
   [Unit]
   Description=Hermes AI Gateway Service
   After=network.target

   [Service]
   Type=simple
   ExecStart=%h/.local/bin/hermes gateway
   Restart=always
   RestartSec=5
   Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin

   [Install]
   WantedBy=default.target
   EOF

   systemctl --user daemon-reload
   systemctl --user enable --now hermes-gateway
   ```

---

### 5. Skills & Tool Extensions

Hermes Agent learns and manages skills stored in `~/.hermes/skills/`.

- **List active skills**:
  ```bash
  hermes skills list
  ```
- **Install / add a skill**:
  ```bash
  hermes skills install <skill-name-or-repo>
  ```
- **Inspect skill definitions**:
  ```bash
  ls -la ~/.hermes/skills/
  ```

---

## Usage & Next Steps

### 1. Interactive Terminal Chat
Start an interactive pair-programming / agent session:
```bash
hermes chat
```

### 2. Single-Command Tasks
Run a one-off task from your command line:
```bash
hermes run "Inspect the git log and write a summary of recent commits"
```

### 3. Piping Input
Feed standard input directly to Hermes:
```bash
cat build.log | hermes run "Diagnose why this build failed and suggest fixes"
```

---

## Troubleshooting

| Issue | Cause | Solution |
| :--- | :--- | :--- |
| `hermes: command not found` | `~/.local/bin` is not in your current `$PATH` | Run `source ~/.bashrc` or add `export PATH="$HOME/.local/bin:$PATH"` to your shell profile. |
| `externally-managed-environment` (PEP 668) | Debian 13 restricts system-wide `pip` installs | The installer manages Python inside an isolated `uv` virtual environment at `~/.hermes/hermes-agent/venv`. Avoid running `sudo pip install`. |
| Playwright / Browser tools failing | Missing shared libraries for Chromium on Debian 13 | Run `hermes doctor --fix` or install dependencies: `sudo apt install -y libnss3 libatk1.0-0 libatk-bridge2.0-0 libgtk-3-0 libx11-xcb1`. |
| Missing search / audio features | `ripgrep` or `ffmpeg` not found | Run `sudo apt-get install -y ripgrep ffmpeg`. |

---

## Updating & Maintenance

To update Hermes to the latest upstream release:

```bash
hermes update
```

To re-verify system health after updates:
```bash
hermes doctor
```
