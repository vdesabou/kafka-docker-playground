
# 🚀 How to use

## 3️⃣ Ways to run

### 💻️ Locally

#### ⚡ Install in one command

Paste this in a terminal (macOS, Linux or Windows WSL 2):

```bash
curl -fsSL https://kafka-docker-playground.io/install.sh | bash
```

It asks before each change, and only does this:

1. **checks** your machine and changes nothing: git, bash 4+, fzf, python3, docker + compose v2 (or Podman), free disk space
2. **installs what is missing** (bash, fzf, git, python3 for the support commands like `playground analyze`, unzip, and on macOS the optional `mawk` with which [playground analyze logs](/playground%20analyze%20logs) reads the logs 2.5x faster) with Homebrew on macOS (on a Mac without Homebrew, it offers to install it first with the [official installer](https://brew.sh), only when a tool or a container engine needs it) or the package manager on Linux, and the [Confluent CLI](https://docs.confluent.io/confluent-cli/current/overview.html) used by the Confluent Cloud examples (Homebrew on macOS, else the official installer into `~/.local/bin`, or the latest archive downloaded directly, SHA-256 checked, when that installer fails)
3. **clones** the repository into `~/kafka-docker-playground` (latest version only), or updates the clone you already have. Confluent employees whose git can read the private `reproduction-models` submodule (an SSH key, or HTTPS credentials such as `gh auth login`, for `github.com/confluentinc`) are offered to fetch it too (`git submodule update --init --remote reproduction-models`); for everyone else it is skipped with one line
4. **offers to install a container engine**, only when none is installed at all (see below)
5. **adds one block** to `~/.zshrc` (or `~/.bashrc`, `~/.bash_profile`), with a backup of the file, so that `playground` and its completion are in your `PATH`:

   ```bash
   # >>> kafka-docker-playground >>>
   export PATH="$HOME/kafka-docker-playground/scripts/cli:$PATH"
   source "$HOME/kafka-docker-playground/scripts/cli/completions.zsh"
   # <<< kafka-docker-playground <<<
   ```

6. **runs** [playground doctor](/playground%20doctor) to check that the container engine is ready

Then open a new terminal and run `playground run`. When the Confluent CLI is installed, the last lines also suggest the one-time setup for fully managed connectors: [your own clusters, and a nightly cleanup](/how-to-use?id=🏗️-recommended-your-own-clusters-and-a-nightly-cleanup).

##### 🐳 Container engine

When no engine answers and none is installed, the installer asks which one to install:

| Platform | Choices | What it runs |
| --- | --- | --- |
| macOS | 🦭 **Podman** (default): free, installed and started for you | `brew install podman docker docker-compose`, links the compose plugin into `~/.docker/cli-plugins`, gives `~/.config` / `~/.local` back to you if a command run with `sudo` made them root-owned (Podman refuses to run otherwise), on Apple silicon installs Rosetta 2 if missing (`sudo softwareupdate --install-rosetta --agree-to-license`) and sets `rosetta = true` in `~/.config/containers/containers.conf` so that amd64-only images (SQL Server, Oracle…) don't run with QEMU, `podman machine init --rootful --cpus 4 --memory 12288 --disk-size 100` (less memory on a Mac with less than 16GB), then [playground switch-podman](/playground%20switch-podman) |
| macOS | 🐳 **Docker Desktop** | `brew install --cask docker-desktop` and `open -a Docker`: accept its agreement in the window, the installer waits for the engine. Give it at least 8GB of memory in Settings > Resources |
| Linux | 🐳 **Docker Engine**: free | Docker's installer (`https://get.docker.com`, Ubuntu, Debian, Fedora, CentOS, RHEL), `sudo systemctl enable --now docker`, and adds you to the `docker` group (applies to your next login) |
| Windows WSL 2 | none | install [Docker Desktop for Windows with the WSL 2 integration](https://docs.docker.com/desktop/features/wsl/). With systemd enabled in the distribution, Docker Engine is offered as on Linux |

> [!WARNING]
> Docker Desktop needs a [paid subscription](https://www.docker.com/pricing/faq/) in companies with more than 250 employees or more than $10 million revenue: check that yours has one, or pick Podman.

- An engine already installed but stopped (Docker Desktop, OrbStack, Rancher Desktop, Colima, Podman) is never replaced: the installer tells you how to start it. On macOS, a `docker` CLI alone (for example left by `brew uninstall podman`) is not an engine: the installer offers to install one.
- `--yes` alone never installs an engine: pass `--engine podman`, `--engine docker-desktop` (macOS), `--engine docker` (Linux) or `--engine none`.
- `--uninstall` leaves the engine installed.

> [!TIP]
> Want to read it first? The script is [docs/install.sh](https://github.com/vdesabou/kafka-docker-playground/blob/master/docs/install.sh). See what it would do without changing anything:
>
> ```bash
> curl -fsSL https://kafka-docker-playground.io/install.sh | bash -s -- --dry-run
> ```

| Option | What it does |
| --- | --- |
| `--dry-run` | show what would be done, change nothing |
| `--yes` | answer yes to every question (no prompt, for scripts) |
| `--dir <path>` | clone somewhere else than `~/kafka-docker-playground` |
| `--no-rc` | do not touch any shell startup file, print the lines to add instead |
| `--no-confluent-cli` | do not install the Confluent CLI (only needed by the Confluent Cloud examples) |
| `--no-reproduction-models` | do not fetch the private `reproduction-models` submodule, even when you can read it |
| `--engine <engine>` | container engine to install when none is found, without asking: `podman` or `docker-desktop` on macOS, `docker` on Linux, `none` |
| `--uninstall` | remove the block from your shell startup files, then offer to delete the folder (default: keep it, it may hold your `playground.ini` and reproduction models) |

Pass options after `bash -s --`, for example `curl -fsSL https://kafka-docker-playground.io/install.sh | bash -s -- --uninstall`. Running it again is safe: it updates the clone and leaves the block as it is.

Prefer to do it by hand? Follow the steps below.

#### ☑️ Prerequisites

* A container engine: [docker](https://docs.docker.com/get-docker/) with the [compose v2 plugin](https://docs.docker.com/compose/install/) (`docker compose` 2.0.0 or greater), or [Podman](/how-to-use?id=%f0%9f%a6%ad-using-podman-instead-of-docker) 5.0 or greater. Give it at least 8GB of memory: Docker Desktop in [Settings > Resources](https://docs.docker.com/desktop/settings-and-maintenance/settings/#resources), Podman with `podman machine init --memory` (see [Setup on macOS](/how-to-use?id=%f0%9f%8d%8f-setup-on-macos)).

* bash 4 or higher. macOS ships bash 3.2: run `brew install bash` with [Homebrew](https://brew.sh/), then check that `bash --version` says 4 or more in a new terminal (Homebrew's `bin` folder, `/opt/homebrew/bin` on Apple silicon or `/usr/local/bin` on Intel, must come before `/bin` in your `PATH`).

* [fzf](https://github.com/junegunn/fzf), used by the menus and completion of the CLI (see its [installation instructions](https://github.com/junegunn/fzf#installation)).

* python3 (3.9 or later, standard library only) is required by the support commands: `playground analyze`, `schema diff|history|import|compare`, `connector-plugin`, `connector diagnose`, `streams status`, `topic check-format`. macOS has it with the Xcode Command Line Tools (`xcode-select --install`), Linux distributions ship it. `unzip` is also needed (`sudo apt-get install -y unzip` on a minimal Linux)

* Internet access when running connector examples: connectors are downloaded from Confluent Hub on the fly.

> [!NOTE]
> Third-party tools (`jq`, `aws`, `az`, `gcloud`…) run in Docker images when they are not on your host, so that the behaviour is the same everywhere. What must be on your host: bash 4+, fzf, python3, unzip, and the Confluent CLI for the Confluent Cloud examples. `gh` is only needed by [playground codespace](/playground%20codespace), and `sf` / `az` by `playground account salesforce setup` / `playground account azure setup`.

> [!WARNING]
> The playground is tested on macOS (Apple silicon) and Linux (Ubuntu and Amazon Linux). It is not tested on Windows: use WSL 2, which the [one command install](/how-to-use?id=%e2%9a%a1-install-in-one-command) supports.

#### 🔽 Clone the repository

```bash
git clone --depth 1 https://github.com/vdesabou/kafka-docker-playground.git
```

> [!TIP]
> `--depth 1` only gets the latest version of the playground, which makes the download much smaller.

#### 🚜 Set up the CLI

Add `scripts/cli` to your `PATH` and source the completion of your shell, in `~/.zshrc` or `~/.bashrc` (details in the [CLI Setup](/cli?id=%f0%9f%9a%9c-setup)):

```bash
export PATH="/path/to/kafka-docker-playground/scripts/cli:$PATH"
source /path/to/kafka-docker-playground/scripts/cli/completions.zsh     # or completions.bash
```

Then open a new terminal and run [playground doctor](/playground%20doctor): it checks that the container engine is reachable, that compose v2 is there and that there is enough memory. It is the one command that still works when the engine is down.

#### 🍏 Apple silicon (ARM64)

Examples are tested on Apple silicon on a best-effort basis (it is a manual process). The result is the arm64 badge of each example in the **[Content](/content.md)** page:

![arm64_results](./images/arm64_results.jpg)

* ![arm64](https://img.shields.io/badge/arm64-native%20support-green): the example works natively.
* ![arm64](https://img.shields.io/badge/arm64-emulation%20required-orange): the example works, with amd64 emulation.
* ![arm64](https://img.shields.io/badge/arm64-not%20working-red): the example **cannot work at all** on Apple silicon: run it on an [AWS EC2 instance](/how-to-use?id=%e2%98%81%ef%b8%8f-on-an-aws-ec2-instance) or in your browser with [GitHub Codespaces](/how-to-use?id=%f0%9f%8c%90-in-your-browser-github-codespaces) (both x86_64).

Emulation is much faster and more reliable with Rosetta 2 than with QEMU, under which some amd64-only images (SQL Server, Oracle, Db2…) hang or crash:

* Docker Desktop: **Use Rosetta for x86_64/amd64 emulation on Apple Silicon** in Settings > General (on by default in recent versions).
* Podman: `rosetta = true` in the `[machine]` table of `~/.config/containers/containers.conf`, before the machine starts. The [one command install](/how-to-use?id=%e2%9a%a1-install-in-one-command) sets it, and installs Rosetta 2 when it is missing (`softwareupdate --install-rosetta --agree-to-license`).

### ☁️ On an AWS EC2 instance

The [playground ec2](/playground%20ec2) CLI command creates and manages AWS EC2 instances (using Cloud Formation) to run kafka-docker-playground, and opens them directly in Visual Studio Code using Remote Development (over SSH).

It is what you want for an example that needs far more CPU or memory than you have, one that must run for hours, or one that does not work on arm64.

Main subcommands are `create`, `open`, `list`, `status`, `start`, `stop`, `delete`, `allow-my-ip`, `sync-repro-folder` and `push-secrets`: check [playground ec2](/playground%20ec2) for the full reference. [playground ec2 auto-stop](/playground%20ec2%20auto-stop) `enable` stops, every day at `--time` (default `20:00`), your instances still running and idle (CPU under 5% for `--idle-minutes`, default 60; tag `playground-keep-running=true` to keep one).

Without the CLI, you can deploy the [Cloud Formation template](https://github.com/vdesabou/kafka-docker-playground/blob/master/cloudformation/kafka-docker-playground.yml) that it uses yourself.

### 🌐 In your browser: GitHub Codespaces

Nothing to install: click the button, log in to GitHub, and after about 2 minutes VS Code opens in your browser with a terminal where `playground run` works.

[![Open in GitHub Codespaces](https://github.com/codespaces/badge.svg)](https://codespaces.new/vdesabou/kafka-docker-playground?quickstart=1)

The codespace is an Ubuntu 26.04 machine (x86_64, 4 cores, 16 GB) set up by [.devcontainer/devcontainer.json](https://github.com/vdesabou/kafka-docker-playground/blob/master/.devcontainer/devcontainer.json): Docker with compose v2, bash 5, fzf, python3 (with pip and venv), yq, the Confluent CLI, podman 5 with its rootful socket already started (Docker is the default engine, [playground switch-podman](/playground%20switch-podman) runs the examples on podman), and `playground` with its completion in the `PATH`. [playground doctor](/playground%20doctor) runs each time it starts. Control Center (port 9021) and Grafana (port 3000) are forwarded to your browser when an example starts them.

| Good to know | |
| --- | --- |
| 💸 Cost | Personal GitHub accounts get a [free monthly quota](https://docs.github.com/en/billing/managing-billing-for-your-products/managing-billing-for-github-codespaces/about-billing-for-github-codespaces) of core hours and storage: on this 4-core machine, the 120 core hours of a Free account make about 30 hours a month, and the pulled images count in the storage. Great to try the playground, less to run it all day. **Stop** the codespace when you are done (it stops by itself after 30 minutes idle) and delete it when you no longer need it. |
| 🐢 First run | The images of a default run (`cp-server`, `cp-server-connect` and `cp-schema-registry` for the default Confluent Platform version) are already in the codespace when it comes from a prebuild. Otherwise they are pulled in the background right after it opens (see **View Creation Log**), and an example started before the end pulls what is still missing. Another `--tag` or an option like Control Center pulls its own images on the first run. |
| 🖥️ ARM64 | The machine is x86_64, so examples marked ![arm64](https://img.shields.io/badge/arm64-not%20working-red) on Apple Silicon work there. |
| 🔐 Credentials | Cloud examples (AWS, GCP, Azure, Confluent Cloud…) need credentials: store them as [Codespaces secrets](https://docs.github.com/en/codespaces/managing-your-codespace/managing-secrets-for-your-codespaces) (they become environment variables), never in a committed file. Do not put customer data in a personal codespace. |
| 🏢 Company policy | Some companies block Codespaces or Docker-in-Docker. Use the [one command install](/how-to-use?id=%e2%9a%a1-install-in-one-command) or [playground ec2](/playground%20ec2) instead. |

> [!TIP]
> `?quickstart=1` in the link reopens your existing codespace instead of creating a new one each time. The same `.devcontainer` also works locally with the VS Code [Dev Containers](https://code.visualstudio.com/docs/devcontainers/containers) extension.

#### 🧠 From the terminal: playground codespace

The same codespaces can be managed from your laptop with [playground codespace](/playground%20codespace), the way [playground ec2](/playground%20ec2) manages EC2 instances. It uses the [GitHub CLI](https://cli.github.com), which needs the `codespace` scope once:

```bash
gh auth refresh -h github.com -s codespace
```

```bash
playground codespace create --suffix 123456        # 👷 pg-<you>-123456 on 4 cores (--machine 8-core), opened in VS Code
playground codespace list                          # 🔘 your codespaces and their state
playground codespace ssh -- playground status      # 🐚 run one command in it (or a shell without --)
playground codespace open --web                    # 🌐 VS Code in the browser
playground codespace push-secrets                  # 🔐 your secrets store, imported into the codespace's own store
playground codespace sync-repro-folder local-to-codespace   # 👉 your reproduction models (codespace-to-local to bring them back)
playground codespace stop                          # 🔴 stop the running ones, 'start' to resume
playground codespace delete                        # ❌ delete them (asks first, shows unpushed work)
```

Without `--codespace`, a command acts on your most recently used codespace (`stop` and `delete` on all of them). Set `PLAYGROUND_CODESPACE_REPO` to create them from your fork.

`playground codespace create --push-secrets --sync-repro-folder` does both once the codespace is available. `push-secrets` resolves your store on your laptop (1Password, macOS Keychain…) and imports it into the store of the codespace (`file` backend), credentials as credentials and plain variables as plain variables: `playground run` there then loads what each example needs, with nothing to install and no 1Password token in the codespace. The values are stored in clear text in the codespace (`secrets.ini`, mode 0600), and **Rebuild Container** empties the home directory: run `push-secrets` again after a rebuild. `reproduction-models` is a private submodule that a codespace cannot clone: run `sync-repro-folder codespace-to-local` before `delete`, nothing else brings back the models written there.

## 🦭 Using Podman instead of Docker

The playground can run on [Podman](https://podman.io) instead of Docker, with nothing to change in
the examples.

It always drives the container engine through the `docker` CLI and the `docker compose` plugin. With
Podman you keep both, and point them at the **rootful Podman socket** with
[playground switch-podman](/playground%20switch-podman) (or `DOCKER_HOST`). The playground detects it
and adapts on its own:

- image builds use Podman's own builder (`DOCKER_BUILDKIT=0` is set automatically), so images patched
  locally, like the connect image with its extra tools, are used and kept
- bind mounts of `/tmp` use the resolved path, `/private/tmp` on macOS, which a Podman machine shares

Run `playground doctor` to check that your engine is ready:

```
$ playground doctor
🩺 Checking the container engine
✅ 'docker' CLI found: Docker version 29.8.1
🦭 engine detected: podman
✅ engine is reachable
✅ 'docker compose' is 5.5.1
✅ engine memory is 11GB
✅ builds use the classic builder (DOCKER_BUILDKIT=0)
✅ podman is running rootful
✅ podman network backend is netavark
✅ docker.io is in the podman search registries
✅ the podman machine shares /Users/me
✅ the podman machine shares /private
✅ the podman machine shares /var/folders
🩺 all good, the podman engine is ready for the playground
```

`playground status` also shows which engine is in use.

### 🍏 Setup on macOS

```bash
podman machine init --rootful --cpus 4 --memory 12288 --disk-size 100
podman machine start

playground switch-podman    # points docker and docker compose at the podman socket, ends with playground doctor
```

- The playground needs at least 8GB of memory.
- Do not pass any `-v` to `podman machine init`. The defaults share `/Users`, `/private` and
  `/var/folders`, which is what the playground mounts from, and any `-v` replaces them.
- An existing machine can be switched to rootful with
  `podman machine stop && podman machine set --rootful && podman machine start`.
- Instead of `playground switch-podman`, you can also
  `export DOCKER_HOST="unix://$(podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}')"`.

### 🐧 Setup on Linux

```bash
# podman, plus netavark and aardvark-dns so that containers resolve each other by name
sudo apt-get install -y podman netavark aardvark-dns    # or: sudo dnf install -y podman

# rootful socket, made accessible to your user's group
sudo mkdir -p /etc/systemd/system/podman.socket.d
sudo tee /etc/systemd/system/podman.socket.d/99-playground.conf << EOF
[Socket]
ListenStream=
ListenStream=/run/podman-api/podman.sock
SocketMode=0660
SocketGroup=$(id -gn)
DirectoryMode=0755
EOF
sudo systemctl daemon-reload
sudo systemctl stop podman.service
sudo systemctl enable --now podman.socket
sudo systemctl restart podman.socket

playground switch-podman    # points docker and docker compose at the podman socket, ends with playground doctor
```

- In a GitHub Codespace, podman is already set up: just run `playground switch-podman`. A codespace has no
  systemd, so `.devcontainer/start-podman.sh` starts the same socket with `podman system service` each time the
  codespace starts.
- The socket is moved out of `/run/podman`, which Podman creates as `0700 root`: a socket in there
  stays unreachable for a regular user whatever its own permissions.
- Instead of `playground switch-podman`, you can also `export DOCKER_HOST="unix:///run/podman-api/podman.sock"`.
- Use the **real compose v2 plugin**, not `podman-compose`. `podman-compose` is a separate
  reimplementation with only partial support for `profiles:` and `build:`, which the playground relies
  on heavily.
- No `docker` CLI on the machine? Install `docker-ce-cli` and `docker-compose-plugin` from Docker's
  repository; neither needs the Docker daemon.
- On distributions with SELinux enforcing (Fedora, RHEL), add this to
  `/etc/containers/containers.conf`, because the playground's bind mounts are not labelled:

  ```toml
  [containers]
  label = false
  ```

### 🔀 Switching between Docker and Podman

[playground switch-podman](/playground%20switch-podman) creates a `podman` docker context, so the switch applies to your current shell and to new ones, with nothing to export (on macOS, the podman machine is started if needed).

[playground switch-docker](/playground%20switch-docker) restores the docker context that was active before. Both commands end with `playground doctor`.

> [!WARNING]
> Containers are not moved between engines: stop the running example first.

> [!NOTE]
> An exported `DOCKER_HOST` takes precedence over the docker context: while it is set, `playground switch-docker` and `playground switch-podman` have no effect. Run `unset DOCKER_HOST` (and remove it from your shell profile) to use them. `playground doctor` shows `🔌 DOCKER_HOST is …` when it is set.

## 🏎️ Start an example

Pick an example in the **[👾 Examples](/examples.md)** page (or the [📋 full list](/content.md)) and run it with [playground run](/playground%20run).

> [!TIP]
> Not sure which one? The **[👾 Examples](/examples.md)** page searches and filters every example, shows its README, Confluent docs, credentials needed and CI status, and turns the environment, versions and `--enable-*` options you pick into the `playground run` command to copy (`playground find-example --browse` opens it locally).

🎬 New here? The bite size session [Run an example: with the menu or with flags](/sessions?id=🕹️-run-an-example-with-the-menu-or-with-flags) shows both ways and the options, in about 4 minutes.


> [!NOTE]
> When some environment variables are required, it is specified in the corresponding `README` file
> 
> Examples:
> 
> * [AWS S3 sink connector](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-aws-s3-sink#aws-setup): file `~/.aws/credentials` or environment variables `AWS_REGION`, `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` are required.
> 
> * [Zendesk source connector](https://github.com/vdesabou/kafka-docker-playground/tree/master/connect/connect-zendesk-source#how-to-run): arguments `ZENDESK_URL`, `ZENDESK_USERNAME` and `ZENDESK_PASSWORD` are required (you can also pass them as environment variables)
>

If there are missing environment variables, you'll need to fix it: [playground secrets check](/playground%20secrets%20check) tells you which ones, and [playground secrets set](/playground%20secrets%20set) stores them once for all your runs (see [below](/how-to-use?id=🔐-storing-credentials-with-playground-secrets)):

<video src="videos/secrets.mp4" autoplay loop muted playsinline controls width="100%"></video>

### 🕹️ The playground run menu

Running [playground run](/playground%20run) without `-f` opens an interactive menu: pick a category and an example, then select options (use `<tab>` to select several at once) before running it.

<video src="videos/run-menu.mp4" autoplay loop muted playsinline controls width="100%"></video>

* on/off options are toggles, `[x]` (in green) when enabled: select one again to disable it
* options that take a value show it once set, for example `🎯 CP version (all components)  --tag  [8.2.0]` (credentials only show `[set]`); Esc in a picker keeps the previous value
* only the options that apply to the example are shown (for example no connector version for an example without connector, no 🔐 Environment for an example that starts its own environment)
* the top border sums up the run (example, CP version, environment, connector version, number of options enabled), the header lists the keys
* the preview pane explains the highlighted entry (what an option adds, its URL, its default and current value), then shows the flags and the equivalent `playground run -f <example> <flags>` command (credentials masked). It warns about combinations that would not work: an error (for example legacy Control Center with CP 8, `--enable-kraft` with CP < 7.4) replaces "🚀 Run the example !" until it is fixed, a warning (for example Control Center with a community image) is only displayed. The same check runs before anything is stopped when not using the menu.
* actions: 🔀 switch to another example in the same folder, keeping the selected options, 🧪 create a reproduction model from the example (see [playground repro bootstrap](/playground%20repro%20bootstrap)), and 🔧 change the CLI preferences (see below)

| Key | Action |
| --- | --- |
| <kbd>Enter</kbd> | select the entry (the cursor skips the group separators and comes back to the entry just changed) |
| <kbd>Tab</kbd> | select several entries, then <kbd>Enter</kbd> |
| <kbd>Ctrl-R</kbd> | run the example |
| <kbd>Ctrl-O</kbd> | open the example files in the editor |
| <kbd>Ctrl-X</kbd> | reset the highlighted option to its default (a value removed, a toggle turned off) |
| <kbd>Ctrl-Y</kbd> | copy the equivalent `playground run` command to the clipboard (pbcopy, wl-copy, xclip, xsel or clip.exe) |
| <kbd>Esc</kbd> / <kbd>Ctrl-C</kbd> | quit without changing anything |

The cursor behaviour and <kbd>Ctrl-Y</kbd> need fzf 0.46 or later.

Once run, the equivalent `playground run -f <example> <flags>` command is saved in the history ([playground history](/playground%20history), [playground re-run](/playground%20re-run)) and, on macOS, copied to the clipboard (disable with `playground config clipboard false`).

#### 🔧 CLI preferences

The **🔧 CLI preferences (playground config)** action opens a submenu with every [playground config](/playground%20config) preference and its current value (`default: …` when it was never set):

![playground run menu: CLI preferences entry](./images/run_menu_config_entry.png)

![playground run menu: CLI preferences submenu](./images/run_menu_config_preferences.png)

* editor used to open files, folders searched for connector zip or jar, copy of the connector config to the clipboard (macOS only)
* kill all containers before each run, deletion of the Confluent Cloud resources left by the last run (`ask`, `true` or `false`), check that the repository is up to date
* check the account of the example before starting it (`account-check-before-run`, see [When an example fails](/how-to-use?id=🩺-when-an-example-fails))
* masked run log of each run, and its folder (see [📄 Sharing a run](/how-to-use?id=📄-sharing-a-run-the-masked-run-log))
* whether fully managed connectors and Grafana are opened in the browser, and in which browser

Pick a preference, then its new value: `true`/`false`, or a list of suggestions for the editor and the browser (type another one and use `<option+enter>`). The change is saved right away, exactly as the matching `playground config` command would, and the submenu stays open until 🔙 Back to the example menu.

#### 📄 Sharing a run: the masked run log

Every `playground run` also writes its output to a text file, with passwords, api keys and tokens masked, ready to attach to a ticket or to send to a colleague or engineering. Its path is the last line of the run:

```
📄 masked log of this run (4 secrets masked), to share with a colleague: /tmp/playground-run-logs/filestream-sink-20261026-151903.log
```

The file starts with a header (the command to re-run, environment, CP and connector versions, playground commit, host and container engine, duration and result), then the whole output of the run without colors and, for a failure, the errors of the connect container (`playground container logs -c connect --errors`):

```
# 📄 playground run log
command:      playground run -f connect/connect-filestream-sink/filestream-sink.sh --tag=8.3.2
environment:  plaintext
CP version:   8.3.2
connector:    default
playground:   1d95feddf
host:         Darwin 27.0.0, docker 29.8.2
started:      2026-10-26T14:19:03Z, duration 0min 23sec
result:       FAILURE (exit code 1)
masking:      secrets are masked with ********, best-effort: review this file before sharing it outside Confluent
```

What is masked: the values of the credentials exported for the example (loaded from `playground secrets`, or variables named `*PASSWORD*`, `*SECRET*`, `*TOKEN*`, `*KEY*`, `*CREDS*`…), the api keys of `playground.ini`, `~/.aws/credentials`, the value of secret-looking keys (`"connection.password": "…"`, `password=…` in properties, JDBC urls and JAAS configs, `password: …` in yaml), private keys, AWS access key ids, JWTs, `Bearer` tokens and `user:password@` in urls. A secret that the example builds itself is not known in advance: **the masking is best-effort, read the file before sharing it outside Confluent**.

* `--run-log-file <file>` writes it to that file, `--no-run-log` skips it for one run
* `playground config run-log false` never writes it, `playground config run-log-folder <folder>` changes the folder (default `/tmp/playground-run-logs`, the last 50 files are kept, readable by you only)
* the example still runs in a terminal (it is run under `script`), so colors, prompts and HTML reports behave as before
* nothing is written in CI, which already keeps the output of each run

### 🔐 Storing credentials with playground secrets

Instead of exporting variables in every shell, store them once with [playground secrets](/playground%20secrets): `playground run` then loads automatically the ones the example declares.

```bash
playground secrets set SALESFORCE_PASSWORD    # 🔐 store it, prompted
playground secrets check -f <example>         # ✅ what is still missing
playground run -f <example>                   # 🚀 loaded for you
```

They are stored in `~/.config/kafka-docker-playground` (never in the repository), with credential values kept in a backend such as macOS Keychain, secret-tool, pass, 1Password or HashiCorp Vault (see [playground secrets backend](/playground%20secrets%20backend)).

> [!TIP]
> 🍪 The deep dive [Credentials and the 1Password setup](/deep-dive-secrets.md) explains the store, the backends, profiles, and how to set up 1Password (desktop app, service account, shared team vault), with a hands-on lab.

> [!TIP]
> ☁️ The examples that run against a third-party account (Salesforce, GCP, Azure, Snowflake, AWS, ServiceNow, Databricks, and your Confluent Cloud clusters) have a setup command each: see [Accounts of the examples](/how-to-use?id=☁️-accounts-of-the-examples) below.

## ☁️ Accounts of the examples

Many examples run against a real third-party account: a Salesforce org, a Google Cloud project, an Azure
subscription, a Snowflake account, AWS keys, a ServiceNow instance, a Databricks workspace, SaaS accounts (Zendesk,
Jira, Marketo, ClickHouse Cloud, Couchbase Capella, MongoDB Atlas, PagerDuty), and your Confluent Cloud clusters for
the fully managed examples. Setting these accounts up by hand (apps, service accounts, roles, keys,
the exact format of each variable) is the longest part of a first run, and a mistake only shows up minutes into it.

`playground account` does that part for you, with the same two commands for every provider:

```bash
playground account <provider> setup      # configure the account once, store the variables
playground account <provider> check      # a few seconds: does the stored login still work, what is missing
```

?> **TL;DR**: before the first run of an example that needs an account, run `playground account <provider> setup`.
When an example fails on a login, a permission or a missing resource, run `playground account <provider> check`
first: it says why, and which examples it breaks.

### 🗺️ Providers

| Provider | Examples | What `setup` does | What `check` verifies | Stays manual | Guide |
| --- | --- | --- | --- | --- | --- |
| `ccloud` | `ccloud/fm-*` | creates your environment `pg-<user>`, one Basic cluster per cloud, their API keys | the environment, each cluster (exists, UP, cloud and region), each API key (exists, belongs to the cluster, lists topics / subjects), free schemas limit, exported variables that hide the profile | being logged in with the confluent CLI | [Confluent Cloud examples](/how-to-use?id=🏗️-recommended-your-own-clusters-and-a-nightly-cleanup) |
| `salesforce` | `connect-salesforce-*`, `fm-salesforce-*` | deploys an External Client App (JWT bearer), a Platform Event and Change Data Capture on Contact | the JWT login like a connector, Platform Event, CDC | signing up for the org, storing the password and security token | [Salesforce examples](/salesforce.md) |
| `gcp` | `connect-gcp-*`, `fm-gcp-*` | enables the APIs, creates a service account with its roles and a key (or `--keyfile` for a key you were given) | the key, each API, billing, missing roles, the Cloud Function and the Realtime Database | creating the project with billing | [GCP examples](/gcp.md) |
| `azure` | `connect-azure-*`, `fm-azure-*` | creates a service principal with its roles and a client secret, registers the resource providers | the login (AADSTS errors), roles, resource providers, leftover resource groups | — | [Azure examples](/azure.md) |
| `snowflake` | `connect-snowflake-sink`, `connect-jdbc-snowflake-*`, `fm-snowflake-*` | turns the account URL into the identifier the examples use, validates the admin login | the login (wrong password, MFA, locked user), roles, default role, edition | signing up for the account | [Snowflake examples](/snowflake.md) |
| `aws` | `connect-aws-*`, `connect-jdbc-aws-*`, `fm-aws-*` | validates the access keys and the region; `--assume-role` creates the IAM role of the assume-role variants | the keys, temporary credentials, region, one probe per service, bucket name, assume role | creating the IAM user and its access key | [AWS examples](/aws.md) |
| `servicenow` | `connect-servicenow-*`, `fm-servicenow-*` | normalizes the URL, wakes the instance up, fixes basic authentication for admin | awake, hibernating, released, 401, the tables | requesting the developer instance | [ServiceNow examples](/servicenow.md) |
| `databricks` | `connect-databricks-delta-lake-sink`, `connect-jdbc-databricks-*`, `fm-databricks-delta-lake-sink` | takes the HTTP path and host from the SQL warehouse, validates the token and the S3 staging bucket, prints the grants | the token, the warehouse, the staging bucket | creating the workspace, running the grants | [Databricks examples](/databricks.md) |
| `zendesk`, `jira`, `marketo`, `clickhouse`, `couchbase`, `mongodb-atlas`, `pagerduty` | see [below](/how-to-use?id=🧾-the-saas-accounts) | asks for the 3 values, puts them in the right form, validates them, stores them | one or two calls: login, and what expires, pauses or idles | signing up | [The SaaS accounts](/how-to-use?id=🧾-the-saas-accounts) |

Each guide has the same sections: what you need, step by step, the `check` output with the likely cause of each
failure, which example needs what, options, good to know.

### 🧾 The SaaS accounts

These accounts have nothing to configure: the examples only need 3 values (URL or host, user, password or token).
What goes wrong is rarely a typo: they are **trial or free accounts that expire, pause or go idle**, and the
connector then fails minutes into the run. `setup` asks for the values (secrets without echo), puts them in the form
the examples use, validates them and stores them; `check` names the case in a few seconds.

```bash
playground account jira setup          # or: JIRA_URL=… JIRA_USERNAME=… JIRA_API_TOKEN=… playground account jira setup
playground account jira check
```

| Provider | Examples | Variables | `check` | Failure modes it names |
| --- | --- | --- | --- | --- |
| `zendesk` | `connect-zendesk-source`, `fm-zendesk-source` | `ZENDESK_URL`, `ZENDESK_USERNAME` (`<email>/token`), `ZENDESK_PASSWORD` (API token) | `users/me`, `tickets` | wrong token, `/token` suffix missing, API token access disabled, trial ended (14 days) |
| `jira` | `connect-jira-source`, `fm-jira-source` | `JIRA_URL`, `JIRA_USERNAME`, `JIRA_API_TOKEN` | `myself`, project search | token expired (Atlassian API tokens expire), wrong site, no project visible |
| `marketo` | `fm-marketo-sink` | `MARKETO_ENDPOINT_URL` (without `/rest`), `MARKETO_CLIENT_ID`, `MARKETO_CLIENT_SECRET` | OAuth token, `leads/describe` | wrong client, `603` (the API role of the LaunchPoint service), sandbox expired |
| `clickhouse` | `connect-clickhouse-sink`, `fm-clickhouse-sink` | `CLICKHOUSE_CLOUD_HOSTNAME`, `_USERNAME`, `_PASSWORD` | `SELECT version()` over HTTPS | authentication failed, service stopped or deleted (trial ended), IP access list; an **idle** service is woken up by the query |
| `couchbase` | `fm-couchbase-sink`, `fm-couchbase-source` | `COUCHBASE_HOSTNAME`, `_USERNAME`, `_PASSWORD`, optional `COUCHBASE_CAPELLA_API_KEY` / `_ORG_ID` / `_PROJECT_ID` / `_CLUSTER_ID` | Capella API: cluster state, allowed IPs | cluster **turned off** (free tier, after 72 hours without use: `setup` turns it back on), API key expired, allowed IPs |
| `mongodb-atlas` | `fm-mongodb-atlas-sink`, `fm-mongodb-atlas-source` | `MONGODB_ATLAS_HOST` (without `mongodb+srv://`), `_USER`, `_PASSWORD` | SRV record, `mongosh` ping (mongo image) | wrong host, authentication failed, cluster **paused** (M0, after 60 days without connections), IP access list |
| `pagerduty` | `connect-pagerduty-sink` | `PAGERDUTY_API_KEY`, `PAGERDUTY_SERVICE_ID`, `PAGERDUTY_USER_EMAIL` | the service, the user | key revoked, service deleted, email not a user of the account |

The fully managed connectors connect from Confluent Cloud IPs: ClickHouse, Couchbase and MongoDB Atlas must allow
them (or `0.0.0.0/0`); `check` reminds it, and shows the allowed IPs of a Capella cluster.

### ⚙️ How they behave

Every `setup` and `check` follows the same rules:

| | `setup` | `check` |
| --- | --- | --- |
| **Changes** | configures the account, then stores the variables with [playground secrets set](/playground%20secrets%20set) | nothing: read-only |
| **Run twice** | changes nothing: existing apps, service accounts, roles and keys are reused while they still work | same answer |
| **Logins** | one browser login at most, in a configuration of its own (your own gcloud / az login is left alone), or the login you already have (`--account`, `--current-login`, `--target-org`) | the stored credentials, exactly like the examples use them |
| **Tools** | the provider's CLI when it needs one (`sf`, `gcloud` or its Docker image, `az`, `aws` or its Docker image); none for the others (the `mongo` image for MongoDB Atlas) | `curl`, `jq`, `openssl` (the `aws` CLI or its image for AWS) |
| **Ends with** | a `check`, waiting for the new roles to apply | one line per item, ✅ / ⚠️ / ❌, each failure with its likely cause and the examples it breaks |
| **Exit code** | 1 when nothing could be stored | 1 when the login fails; a missing item that only some examples need is a warning |

Common flags of `setup`: `--no-store` prints the `export` commands instead of storing (a throwaway account, a test),
and `--dry-run`, where it exists, prints what would be created.

### 🔐 Where the values go

`setup` stores the variables in your secrets store (macOS Keychain, 1Password, Vault…, see
[Credentials and the 1Password setup](/deep-dive-secrets.md)), never in the repository, and `playground run` loads,
for each example, the ones it needs. Keys and certificates that must be files (the Salesforce keystore, the GCP key)
are kept in `~/.config/kafka-docker-playground/`.


### 🩺 When an example fails

`playground run` already runs the `check` of the example's provider before stopping or starting anything (a few
seconds). If the login fails, the run stops right there, with the `setup` command to fix it; an item only some
examples need is shown and the run goes on. Not in CI; to turn it off: `playground config account-check-before-run false`.

Otherwise, or for a closer look:

1. `playground account <provider> check`: a login refused, a role missing, an API disabled, an instance hibernating…
2. `playground secrets check -f <example>`: which variables the example needs, and where each one comes from (or
   that it is missing).
3. The guide of the provider: the table of `check` messages and their likely causes.

**CLI reference**: [playground account](/playground%20account) · [playground secrets](/playground%20secrets) ·
[Which command do I need?](/which-command.md)

## 🌤️ Confluent Cloud examples

Use [playground run](/playground%20run). Below, the menu shows the Confluent Cloud options of a fully managed connector example (it quits before running it):

<video src="videos/ccloud-run-menu.mp4" autoplay loop muted playsinline controls width="100%"></video>

All you have to do is to be already logged in with [confluent CLI](https://docs.confluent.io/confluent-cli/current/overview.html#confluent-cli-overview) (`confluent login --save`).

### 🏗️ Recommended: your own clusters, and a nightly cleanup

Set it up once, in your organization or in one shared by your team, right after the install: without it, each run of a fully managed example creates a cluster just for itself (minutes to wait, billed until `playground stop`), and a connector you forget is billed per task-hour until someone deletes it.

```bash
confluent login --save                                        # a saved login: the nightly cleanup runs without you
playground account ccloud setup --dry-run                     # the plan: nothing is created
playground account ccloud setup                               # environment pg-<user>, clusters pg-<user>-aws|gcp|azure, API keys
playground account ccloud check                               # later: is all of it still there and valid? (read-only)
playground cloud-resources nightly-cleanup enable     # delete what your examples leave running, every night at 02:00
```

* [playground account ccloud setup](/playground%20account%20ccloud%20setup) creates an environment `pg-<user>` with one Basic cluster per cloud (`--cloud aws|gcp|azure`, and `--cloud databricks` for an AWS `us-east-2` one used by the Databricks example), with API keys owned by you, and stores all the variables of this section in your [secrets profile](/deep-dive-secrets.md). Every `playground run` of a fully managed example then uses the cluster of the right cloud: no cluster to wait for on each run, and no topic shared with colleagues. The AWS / Azure regions follow `AWS_REGION` / `AZURE_REGION`. Run it again any time: what exists is reused. [playground account ccloud check](/playground%20account%20ccloud%20check) verifies, read-only, that the environment, clusters and API keys stored in the profile still exist and work (a deleted key, a wrong secret, a cluster on the wrong cloud, a variable exported in your shell that hides the profile).
* [playground cloud-resources nightly-cleanup](/playground%20cloud-resources%20nightly-cleanup) `enable` schedules, every night (`--time`, default `02:00`; a launchd agent on macOS, a crontab line on Linux), the deletion of your connectors `*_<user>` on any cluster of the organization with their dlq/success/error topics, of the `pg-<user>-sa-*` environments the playground creates when no cluster is set, and of the topics your runs created on shared clusters. It keeps your own clusters and their topics, and never deletes service accounts nor API keys. `--resource aws --resource gcp --resource azure` adds the leftovers of the AWS, GCP and Azure examples (a cloud whose credentials would need a prompt at night is skipped, with a notification). It needs the saved login of `confluent login --save`: when the `confluent` CLI is logged out, the run does nothing and says so (a notification on macOS). `status` shows what the last runs deleted, `disable` removes it; the log is in `~/Library/Logs/kafka-docker-playground/nightly-cleanup.log` on macOS, `~/.local/state/kafka-docker-playground/nightly-cleanup.log` on Linux. For what the cleanups don't know about (a cluster created by hand), [playground cloud-resources cost-reminder](/playground%20cloud-resources%20cost-reminder) notifies you of what is still billed. All the cleanups and what each one deletes: [🧹 Cleanup and scheduled jobs](/toolkit-cleanup.md); the full model: [deep dive: fully managed connectors](/deep-dive-fully-managed.md).

> [!WARNING]
> Variables exported in your shell (`export CLUSTER_NAME=…` in `~/.zshrc`) win over the secrets profile: remove them, `playground account ccloud setup` and `playground account ccloud check` warn about them.

> [!TIP]
> The playground suggests these commands where they help: at the end of the [one-line installer](/how-to-use?id=⚡-install-in-one-command) when the Confluent CLI is installed, at the end of `playground account ccloud setup` when the nightly cleanup is not scheduled, and, when you don't use them yet, at the end of `playground run` of a Confluent Cloud example and in `playground status` (at most once a day each). Hide the tips of `run` and `status` with `playground config set ccloud-hints.enabled false`.

### ⚙️ Other ways: a cluster per run, or clusters you created yourself

By default, without any cluster set, a new Confluent Cloud environment with a Cluster will be created.

You can configure the new cluster by using flags with [playground run](/playground%20run) command or just by setting environment variables:

* `--cluster-type` (or `CLUSTER_TYPE` environment variable): the type of cluster (possible values: `basic`, `standard` and `dedicated`, default `basic`)
* `--cluster-cloud` (or `CLUSTER_CLOUD` environment variable): The Cloud provider (possible values: `aws`, `gcp` and `azure`, default `aws`)
* `--cluster-region` (or `CLUSTER_REGION` environment variable): The Cloud region (use `confluent kafka region list` to get the list, default `eu-west-2` for aws, `westeurope` for azure and `europe-west2` for gcp)
* `--cluster-environment` (or `ENVIRONMENT` environment variable) (optional): The environment id where you want your new cluster (example: `txxxxx`) 

In case you want to use your own existing cluster, you need to setup, in addition to previous ones:

* `--cluster-name` (or `CLUSTER_NAME` environment variable): The cluster name
* `--cluster-creds` (or `CLUSTER_CREDS` environment variable): The Kafka api key and secret to use, separated with a colon (example: `<API_KEY>:<API_KEY_SECRET>`)
* `--cluster-schema-registry-creds` (or `SCHEMA_REGISTRY_CREDS` environment variable) (optional, if not set, the key of another cluster of the same environment already used on this machine is reused, else a new one owned by you is created): The Schema Registry api key and secret to use, separated with a colon (example: `<SR_API_KEY>:<SR_API_KEY_SECRET>`)

🤖 For [Fully Managed connectors](/content?id=%f0%9f%a4%96-fully-managed-connectors), as examples are [dependent of cloud providers](https://docs.confluent.io/cloud/current/connectors/index.html#cloud-platforms-support), you have the possibility to define specific existing clusters per cloud provider:

* AWS:

```bash
AWS_CLUSTER_NAME
AWS_CLUSTER_REGION
AWS_CLUSTER_CLOUD
AWS_CLUSTER_CREDS
```

* GCP:

```bash
GCP_CLUSTER_NAME
GCP_CLUSTER_REGION
GCP_CLUSTER_CLOUD
GCP_CLUSTER_CREDS
```

* AZURE:

```bash
AZURE_CLUSTER_NAME
AZURE_CLUSTER_REGION
AZURE_CLUSTER_CLOUD
AZURE_CLUSTER_CREDS
```

For example, if you're running an AZURE Fully Managed connector example and `AZURE_CLUSTER_NAME` is set, then this cluster will be used even if you have `CLUSTER_NAME` set. The same goes for any example that requires a cloud (it calls `bootstrap_ccloud_environment "aws" "$AWS_REGION"`), and `AWS_DATABRICKS_CLUSTER_*` is used by the Databricks example. `playground account ccloud setup` sets all of them for you.

### 🧹 What is still running, and cleaning up

```bash
playground cloud-resources ccloud list                         # your connectors, environments, clusters, service accounts, API keys and topics, org-wide
playground cloud-resources cleanup --resource ccloud --dry-run # what would be deleted, then run it without --dry-run
playground cloud-resources nightly-cleanup status              # is the nightly cleanup scheduled, and what did it delete
```

Everything is matched on your username: the connectors `*_<user>` and the `pg-<user>-*` names. A colleague's connector, topic or key is never touched. The [🍪 deep dive on fully managed connectors](/deep-dive-fully-managed.md) has the details, and [🧹 Cleanup and scheduled jobs](/toolkit-cleanup.md) lists every cleanup command and scheduled job in one place.

### 👤 Fully managed connectors with a service account

Add `--ccloud-service-account` (or tick *👤 Connector service account* in the run menu) to run the fully managed connectors of an example with a [service account](https://docs.confluent.io/cloud/current/connectors/service-account.html) (`kafka.auth.mode=SERVICE_ACCOUNT`) and the ACLs of the documentation, instead of an API key. Then remove or deny ACLs with `playground rbac acl --connector <connector>` to reproduce authorization errors: see [Fully managed connectors with a service account](/toolkit-fully-managed?id=%f0%9f%91%a4-fully-managed-connectors-with-a-service-account).

![playground run menu: Connector service account toggle](./images/run_menu_ccloud_service_account.png)

## 🪄 Specify versions

[playground run](/playground%20run) options set the versions, or pick them in its menu:

![specify versions](./images/versions.jpg)

### 🎯 For Confluent Platform (CP)

By default, the latest Confluent Platform version supported by the playground is used (currently CP 8.4.1, which is [KRaft](/how-to-use?id=📡-kraft-mode) only). Use `--tag` option of [playground run](/playground%20run) (or `TAG` environment variable) to run with another version.

> [!TIP]
> You can also change cp version while running an example using [playground update-version](/playground%20update-version)

### 🔗 For Connectors

By default, for each connector, the latest available version on [Confluent Hub](https://www.confluent.io/hub/) is used. 

The only 2 exceptions are:

* replicator which is using same version as CP (but you can force a version using `REPLICATOR_TAG` environment variable)
* JDBC which is using same version as CP (but only for CP version lower than 6.x)

Each latest version used is specified on the [Connectors list](/content?id=%f0%9f%94%97-connectors).

The playground has 3 different ways to use different connector version when running a connector example:

1. Specify the connector version (`--connector-tag` using [playground run](/playground%20run) command)

2. Specify a connector ZIP file (`--connector-zip` using [playground run](/playground%20run) command)

3. Specify a connector JAR file (`--connector-jar` using [playground run](/playground%20run) command)

*Example:*

```bash
00:33:47 ℹ️ 🎯☕ CONNECTOR_JAR (--connector-jar option) is set with /tmp/kafka-connect-http-1.7.7-SNAPSHOT.jar
/home/me/kafka-docker-playground/scripts/../confluent-hub/confluentinc-kafka-connect-http/lib/kafka-connect-http-1.7.6.jar
00:33:48 ℹ️ 🔮 Replacing kafka-connect-http-1.7.6.jar by kafka-connect-http-1.7.7-SNAPSHOT.jar
```

When the jar to replace cannot be found automatically, you select it in a list:

```bash
11:02:43 ℹ️ 🎯☕ CONNECTOR_JAR (--connector-jar option) is set with /tmp/debezium-connector-postgres-2.5.4-SNAPSHOT.jar
ls: cannot access '/home/me/kafka-docker-playground/scripts/../confluent-hub/debezium-debezium-connector-postgresql/lib/debezium-connector-postgresql-2.5.4.jar': No such file or directory
11:02:44 ❗ ☕ debezium-debezium-connector-postgresql/lib/debezium-connector-postgresql-2.5.4.jar does not exist, the jar name to replace could not be found automatically
11:02:44 ℹ️ ☕ Select the jar to replace:
1) debezium-api-2.5.4.Final.jar
2) debezium-connector-postgres-2.5.4.Final.jar
3) debezium-core-2.5.4.Final.jar
```

> [!NOTE]
> You can use both `--connector-tag` and `--connector-jar` at the same time (along with `--tag`), but `--connector-tag` and `--connector-zip` are mutually exclusive.

To install **other versions of the connector next to it** (CP 8.1+, [KIP-891](https://cwiki.apache.org/confluence/display/KAFKA/KIP-891%3A+Running+multiple+versions+of+Connector+plugins)), use `--connector-extra-version` (comma-separated). A connector picks one with `"connector.plugin.version": "1.7.12"`, and runs the latest version installed without it:

```bash
playground run -f connect/connect-http-sink/http_no_auth.sh --connector-extra-version 1.7.12
```

```text
🔢 Installing confluentinc/kafka-connect-http:1.7.12 next to 1.7.15 (KIP-891): a connector with "connector.plugin.version": "1.7.12" runs it
```

`playground connector plugins` then lists both versions. Move a connector to a version (it validates, updates the config and waits for the tasks), and back to the latest one. A version that is not installed yet is installed next to the others, then connect restarts (every connector restarts once; `--no-install` refuses instead):

```bash
playground connector set-plugin-version --connector http-sink --version 1.7.12
playground connector set-plugin-version --connector http-sink --version latest
```

`playground connector status` shows the version each connector runs (`🔢 plugin version: 1.7.12`), and `playground update-version` installs the extra versions again. In an example with several connector plugins, a bare version is for the first one of `CONNECT_PLUGIN_PATH`: use `owner/name:version` for the others (`--connector-extra-version 1.6.3,confluentinc/kafka-connect-http:1.7.12`).

> [!NOTE]
> For more information about the Connect image used, check [here](/how-it-works?id=🔗-connect-image-used).

> [!TIP]
> You can also change connector(s) version(s) while running an example using [playground update-version](/playground%20update-version)

## 🧽 Keeping the disk of the container engine under control

Every Confluent Platform version you run keeps a dozen images on disk (several GB), and the connect images patched or
built locally leave dangling images and build cache behind. [playground remove-cp-docker-images](/playground%20remove-cp-docker-images)
removes old versions on demand; [playground docker-cleanup](/playground%20docker-cleanup) does it every week by itself (see also
[🧹 Cleanup and scheduled jobs](/toolkit-cleanup.md)):

```bash
playground docker-cleanup run --dry-run    # what it would remove now
playground docker-cleanup enable           # every Sunday at 10:00 (--day, --time, --older-than 60, --max-build-cache 10)
playground docker-cleanup status           # when, and what the last runs freed
```

Each run removes the Confluent Platform versions not used for `--older-than` days (never the default TAG, the TAG of the
current run, nor a version used by a container; a version whose last use is unknown, as with podman which records no pull
date, is kept `--older-than` days after the first time it was listed), the dangling images, and the build cache above `--max-build-cache` GB
(least recently used first; its layers shared with images don't count, they are freed with the images). None of them touches what a container or a build in progress uses, so it also runs while
examples run; volumes are never removed. A launchd agent on macOS (also run when the Mac wakes up after that time), a
crontab line on Linux; a macOS notification tells how much was freed.

## 🐳 Overriding Confluent Platform Docker images and tags

Community images can be selected with [playground run](/playground%20run) options (or in the menu):

* `--connect-community-image`: connect runs `confluentinc/cp-kafka-connect` instead of `confluentinc/cp-server-connect` (monitoring interceptors are disabled)
* `--kafka-community-image`: broker and controller run `confluentinc/cp-kafka` instead of `confluentinc/cp-server` (Confluent Metrics Reporter and Telemetry Reporter are disabled)

Docker images being used can also be overridden by exporting following environment variables:

* zookeeper (`CP_ZOOKEEPER_IMAGE`) (CP < 8 only)
* kafka (`CP_KAFKA_IMAGE`)
* connect (`CP_CONNECT_IMAGE`)
* schema-registry (`CP_SCHEMA_REGISTRY_IMAGE`)
* control-center (`CP_CONTROL_CENTER_IMAGE`)
* ksqlDb (`CP_KSQL_IMAGE`)
* ksqlDB CLI (`CP_KSQL_CLI_IMAGE`)
* rest-proxy (`CP_REST_PROXY_IMAGE`)

Docker images tags being used can be overridden by exporting following environment variables (or with the [playground run](/playground%20run) option, when there is one):

* zookeeper (`CP_ZOOKEEPER_TAG`) (CP < 8 only)
* kafka (`CP_KAFKA_TAG`)
* connect (`CP_CONNECT_TAG`, `--connect-tag`)
* schema-registry (`CP_SCHEMA_REGISTRY_TAG`, `--schema-registry-tag`, not for ccloud examples)
* control-center (`CP_CONTROL_CENTER_TAG`, `--control-center-tag`): a Control Center Next Gen version (for example `2.6.1`, default `latest`), or a CP version with legacy Control Center
* ksqlDb (`CP_KSQL_TAG`) and ksqlDB CLI (`CP_KSQL_CLI_TAG`): `--ksqldb-tag` sets both
* rest-proxy (`CP_REST_PROXY_TAG`)

The java applications that some examples build (Kafka Streams, producers, consumers) use the Apache Kafka clients matching the CP version (`KAFKA_CLIENT_TAG`, CP 8.2 → 4.2.0). `--client-version 3.7.1` (`CLIENT_VERSION`) pins another version, a patch version included, for example the customer's Kafka Streams version. For the client examples (`other/client-*`, `ccloud/client-*`), it is the version of their client (librdkafka, confluent-kafka-python…). Press <kbd>TAB</kbd> after `--client-version` (with `-f` typed before it, otherwise the last example run is used) to pick one of the published versions of that client in fzf, releases first; the interactive menu offers the same list.

*Example:* schema registry 7.9.1 with everything else on the default version:

```bash
playground run -f datagen-source<tab> --schema-registry-tag 7.9.1
```

## 📡 KRaft mode

[KRaft](https://docs.confluent.io/platform/current/kafka-metadata/kraft.html) is enabled by default when used with CP 8+. For CP 7.4 to 7.9, you can force it with `--enable-kraft` option of [playground run](/playground%20run) (or by setting environment variable `ENABLE_KRAFT`). It is refused for CP < 7.4, and has no effect with CP 8+.

In KRaft mode, a `controller` container replaces the `zookeeper` container (its JMX port is `10005`). ZooKeeper is only used with CP < 8 when `ENABLE_KRAFT` is not set.

## ⛳ Options

Selecting options is really easy with [playground run](/playground%20run) menu:

![options](./images/options.jpg)

> [!NOTE]
> The `ENABLE_*` environment variables below (`ENABLE_KSQLDB=1`, `ENABLE_CONTROL_CENTER=1`…) are the same as the matching `--enable-*` option: when one is exported in your shell, [playground run](/playground%20run) prints `🌱 ENABLE_CONTROL_CENTER is set in your shell: same as --enable-control-center` and adds the option to the run, so that `playground history`, `playground re-run` and the run log replay it. Unset it (`unset ENABLE_CONTROL_CENTER`) to stop enabling the component on every run.

| Option | Environment variable | What it adds | Reachable at |
| --- | --- | --- | --- |
| [`--enable-ksqldb`](/how-to-use?id=🚀-enabling-ksqldb) | `ENABLE_KSQLDB` | `ksqldb-server` and `ksqldb-cli` | http://127.0.0.1:8088 |
| [`--enable-control-center`](/how-to-use?id=💠-enabling-control-center) | `ENABLE_CONTROL_CENTER` | Control Center Next Gen | http://127.0.0.1:9021 |
| `--enable-legacy-control-center` | `ENABLE_LEGACY_CONTROL_CENTER` | legacy Control Center (CP < 8) | http://127.0.0.1:9021 |
| [`--enable-conduktor`](/how-to-use?id=🐺-enabling-conduktor-platform) | `ENABLE_CONDUKTOR` | Conduktor Platform | http://127.0.0.1:8080/console |
| [`--enable-rest-proxy`](/how-to-use?id=🧲-enabling-rest-proxy) | `ENABLE_RESTPROXY` | `rest-proxy` | http://127.0.0.1:8082 |
| [`--enable-multiple-brokers`](/how-to-use?id=🔢-enabling-multiple-brokers) | `ENABLE_KAFKA_NODES` | `broker2`, `broker3` | |
| [`--enable-multiple-controllers`](/how-to-use?id=🗳️-enabling-multiple-controllers) | `ENABLE_CONTROLLER_NODES` | `controller2`, `controller3` (or `zookeeper2`, `zookeeper3`) | |
| [`--enable-multiple-connect-workers`](/how-to-use?id=🥉-enabling-multiple-connect-workers) | `ENABLE_CONNECT_NODES` | `connect2`, `connect3` | |
| [`--enable-sql-datagen`](/how-to-use?id=🌀-enabling-sql-datagen) | | a SQL load after the example | |
| [`--enable-jmx-grafana`](/how-to-use?id=📊-enabling-jmx-grafana) | `ENABLE_JMX_GRAFANA` | Grafana, Prometheus, Pyroscope | http://127.0.0.1:3000 |
| [`--enable-kcat`](/how-to-use?id=🐈‍⬛-enabling-kcat) | `ENABLE_KCAT` | `kcat` | |
| [`--enable-flink`](/how-to-use?id=🐹-enabling-flink) | `ENABLE_FLINK` | Flink job manager and task manager | http://127.0.0.1:18081 |

### 🚀 Enabling ksqlDB

By default, `ksqldb-server` and `ksqldb-cli` containers (see [`environment/plaintext/docker-compose.yml`](https://github.com/vdesabou/kafka-docker-playground/blob/master/environment/plaintext/docker-compose.yml)) are not started for every test.

You can enable this with `--enable-ksqldb` option of [playground run](/playground%20run) or by setting environment variable `ENABLE_KSQLDB=1` in your shell.

🧮 Then run ksqlDB statements and inspect the streams, tables and queries with [playground ksqldb](/playground%20ksqldb), instead of `docker exec ksqldb-cli ksql` or `curl` on the REST API (`http://127.0.0.1:8088`):

```bash
# one ksql cli session: SET 'auto.offset.reset' applies to the statements that follow it in the same call
playground ksqldb sql << 'EOF'
SET 'auto.offset.reset' = 'earliest';
CREATE STREAM orders (id INT, product VARCHAR) WITH (kafka_topic='orders', value_format='json', partitions=1);
CREATE TABLE orders_by_product AS SELECT product, COUNT(*) AS nb FROM orders GROUP BY product EMIT CHANGES;
INSERT INTO orders (id, product) VALUES (1, 'foo');
EOF

playground ksqldb wait                                   # the persistent queries are RUNNING and have no lag (instead of a sleep)
playground ksqldb sql <<< "SELECT * FROM orders_by_product WHERE product = 'foo';"
playground ksqldb list                                   # streams, tables, queries and their state
playground ksqldb describe --source orders_by_product    # fields, queries with their lag, statistics, errors
```

A failing statement makes `playground ksqldb sql` exit with code 1 (the other statements are still run): add `--ignore-errors` when the failure is expected. A push query (`EMIT CHANGES`) needs a `LIMIT` or `--query-timeout`, otherwise it is stopped after `--max-wait` seconds.

🍪 Pull vs push queries, an empty table, skipped records and the processing log, tombstones: read the [ksqlDB deep dive](/deep-dive-ksqldb.md).

### 💠 Enabling Control Center

By default, `control-center` container (see [`environment/plaintext/docker-compose.yml`](https://github.com/vdesabou/kafka-docker-playground/blob/master/environment/plaintext/docker-compose.yml)) is not started for every test.

You can enable this with `--enable-control-center` option of [playground run](/playground%20run) or by setting environment variable `ENABLE_CONTROL_CENTER=1` in your shell.

Control Center "Next Gen" (image `confluentinc/cp-enterprise-control-center-next-gen`) is used by default. If you want to use the legacy image, use `--enable-legacy-control-center` option of [playground run](/playground%20run) (it also enables Control Center), or set environment variable `ENABLE_LEGACY_CONTROL_CENTER=1` in your shell. Legacy Control Center is only available for CP < 8.

Use `--control-center-tag` to select the Control Center version (see [above](/how-to-use?id=🐳-overriding-confluent-platform-docker-images-and-tags)).

Control Center is reachable at http://127.0.0.1:9021

### 🐺 Enabling Conduktor Platform

By default, [`Conduktor Platform`](https://www.conduktor.io) container is not started for every test. 

You can enable this with `--enable-conduktor` option of [playground run](/playground%20run) or by setting environment variable `ENABLE_CONDUKTOR=1` in your shell.

Conduktor is reachable at [http://127.0.0.1:8080/console](http://127.0.0.1:8080/console). On first launch, Conduktor Console shows a welcome screen where you create your own admin account (any email and password, and accept the EULA); these credentials are then used to sign in next time.

### 🧲 Enabling REST Proxy

By default, `rest-proxy` container is not started for every test.

You can enable this with `--enable-rest-proxy` option of [playground run](/playground%20run) or by setting environment variable `ENABLE_RESTPROXY=1` in your shell.

REST Proxy is reachable at [http://127.0.0.1:8082](http://127.0.0.1:8082).

### 🔢 Enabling multiple brokers

By default, there is only one kafka node enabled. To enable three nodes, select it in menu or use `--enable-multiple-brokers` option of [playground run](/playground%20run).

With three nodes, the internal topics (`__consumer_offsets`, `__transaction_state`, `connect-offsets`, `connect-configs`, `connect-status`, `_confluent-license`, `_confluent-link-metadata`…) are created with 3 replicas and a min ISR of 2, like in production: a broker can be stopped (`playground broker stop`) or restarted (`playground broker rolling-restart`) without making them unavailable. With one node, they have 1 replica. See the [brokers and transactions deep dive](/deep-dive-broker.md).

### 🗳️ Enabling multiple controllers

By default, there is only one KRaft controller (or, with CP < 8 in ZooKeeper mode, one ZooKeeper node). To get a quorum of three, select it in menu or use `--enable-multiple-controllers` option of [playground run](/playground%20run):

| Mode | Containers | Settings |
| --- | --- | --- |
| KRaft (CP ≥ 8, or `--enable-kraft`) | `controller`, `controller2`, `controller3` (node ids 4, 5 and 6, JMX ports 10005, 12005, 13005) | `controller.quorum.voters=4@controller:9093,5@controller2:9093,6@controller3:9093` |
| ZooKeeper | `zookeeper`, `zookeeper2`, `zookeeper3` (JMX ports 9999, 12999, 13999) | `zookeeper.connect=zookeeper:2181,zookeeper2:2181,zookeeper3:2181` |

One node of the quorum can then be stopped (`playground container kill -c controller2`) without making the cluster unavailable: `playground broker health` shows the KRaft quorum, its leader and the lag of each voter. It works with every environment except the `mdc-*` ones (one ZooKeeper / controller per cluster), where it is ignored. On `cfk` and `cfk-rbac`, the `KRaftController` CR gets 3 replicas (pods `kraftcontroller-0`, `kraftcontroller-1`, `kraftcontroller-2`; `-c controller2` resolves to `kraftcontroller-1`), or the `Zookeeper` CR with `cfk` in ZooKeeper mode (pods `zookeeper-0`, `-1`, `-2`). Combine it with `--enable-multiple-brokers` for a cluster without any single point of failure.

### 🥉 Enabling multiple connect workers

By default, there is only one connect node enabled. To enable three connect nodes, select it in menu or use `--enable-multiple-connect-workers` option of [playground run](/playground%20run).

`connect2` and `connect3` get the `connect` configuration of the example: the playground generates a copy of the example's docker-compose override file with them under `/tmp/playground-connect-workers/`, the example's own file is not modified.

### 🌀 Enabling SQL Datagen

For the JDBC, Debezium, Oracle CDC and XStream source examples (Oracle, MySQL, MariaDB, PostgreSQL, SQL Server, self-managed and fully managed), the `--enable-sql-datagen` option of [playground run](/playground%20run) keeps inserting rows once the example is done: the `benchmark-load.bash` of the example, one row per transaction, in 5 parallel sessions, for 10 minutes (`SQL_DATAGEN_SESSIONS`, `SQL_DATAGEN_DURATION`). See [Databases: keep a load running](/toolkit-performance?id=%f0%9f%8c%aa%ef%b8%8f-databases-keep-a-load-running-with-enable-sql-datagen).

### 🎯 Starting only some services

Set environment variable `START_SERVICES` with a space-separated list of services (example: `START_SERVICES="broker schema-registry connect"`) to start only those services of the environment.

> [!WARNING]
> The example is not changed: when it uses a service that is not started (for example Schema Registry with an Avro converter), it fails.

### 📊 Enabling JMX Grafana

By default, Grafana dashboard using JMX metrics is not started for every test.

You can enable this with `--enable-jmx-grafana` option of [playground run](/playground%20run) or by setting environment variable `ENABLE_JMX_GRAFANA=1` in your shell.

📊 Grafana is reachable at [http://127.0.0.1:3000](http://127.0.0.1:3000)
🛡️ Prometheus is reachable at [http://127.0.0.1:9090](http://127.0.0.1:9090) (it scrapes the JMX exporters every 15 s)
📛 [Pyroscope](https://grafana.com/docs/pyroscope/latest/) is reachable at [http://127.0.0.1:4040](http://127.0.0.1:4040)

It works with the single-cluster environments and with the multi data center environment `mdc-plaintext`: there, the `env` variable of the dashboards picks the cluster (`europe` or `us`), and the Kafka Lag Exporter watches both clusters (see [environment/mdc-plaintext](https://github.com/vdesabou/kafka-docker-playground/tree/master/environment/mdc-plaintext)).

> [!TIP]
> [playground connector benchmark](/toolkit-performance?id=%f0%9f%93%8a-grafana) annotates its measure on the Kafka Connect, connector and Kafka cluster dashboards, and links to them at the time of the run.

#### Grafana dashboards

List of provided dashboards:
 - Confluent Platform overview
 - Zookeeper cluster (CP < 8 only)
 - Kafka cluster
 - Kafka topics
 - Kafka quotas
 - Schema Registry cluster
 - Kafka Connect cluster
 - ksqlDB cluster
 - Kafka streams RocksDB
 - Kafka Clients
 - Oracle CDC source Connector
 - Oracle XStream CDC source Connector
 - Debezium CDC source Connectors
 - Mongo source and sink Connector
 - Kafka lag exporter (no screenshot)
 - Cluster Linking (no screenshot): with the `mdc-plaintext` environment, for example `playground run -f multi-data-center/cluster-linking/start-plaintext.sh --enable-jmx-grafana`
 - Flink (no screenshot)


<!-- tabs:start -->

#### **Confluent Platform overview**

![Confluent Platform overview](images/confluent-platform-overview.png)

#### **Zookeeper cluster (CP < 8 only)**

![Zookeeper cluster dashboard](images/zookeeper-cluster.png)

#### **Kafka cluster**

![Kafka cluster dashboard 0](images/kafka-cluster-0.png)
![Kafka cluster dashboard 1](images/kafka-cluster-1.png)

#### **Kafka topics**

![Kafka topics](images/kafka-topics.png)

#### **Kafka quotas**

For Kafka to output quota metrics, at least one quota configuration is necessary.

A quota can be configured using:

```bash
playground quota set --user unknown --client-id unknown --producer-byte-rate 10000 --consumer-byte-rate 30000 --request-percentage 0.2
```

See [playground quota](/playground%20quota) to display (`quota get`) and remove (`quota delete`) quotas, or to set one on the tasks of a connector (`--connector`).

![Kafka quotas](images/kafka-quotas.png)

#### **Schema Registry cluster**

![Schema Registry cluster](images/schema-registry-cluster.png)

#### **Kafka Connect cluster**

![Kafka Connect cluster dashboard 0](images/kafka-connect-cluster-0.png)
![Kafka Connect cluster dashboard 1](images/kafka-connect-cluster-1.png)

#### **ksqlDB cluster**

![ksqlDB cluster dashboard 0](images/ksqldb-cluster-0.png)
![ksqlDB cluster dashboard 1](images/ksqldb-cluster-1.png)

#### **Kafka streams RocksDB**

![kafkastreams-rocksdb 0](images/kafkastreams-rocksdb.png)

#### **Kafka Clients**

![Kafka Producer](images/kafka-producer.png)

![Kafka Consumer](images/kafka-consumer.png)

#### **Oracle CDC source Connector**

![oraclecdc](images/oraclecdc.jpg)

#### **Oracle XStream CDC source Connector**

![oraclexstreamcdc](images/oraclexstreamcdc.jpg)

#### **Debezium CDC source Connectors**

![debezium](images/debezium.png)

#### **Mongo source and sink Connector**

![mongo](images/mongo.png)

<!-- tabs:end -->


### 🐈‍⬛ Enabling kcat

By default, [edenhill/kcat](https://github.com/edenhill/kcat) is not started for every test. 

You can enable this with `--enable-kcat` option of [playground run](/playground%20run) or by setting environment variable `ENABLE_KCAT=1` in your shell.

Then you can use it with:

```bash
playground container exec -c kcat --command "kcat -b broker:9092 -L"
```

### 🐹 Enabling Flink

By default, Flink task/jobmanager is not started for every test. 

You can enable Flink for any connector using plaintext deployment with `--enable-flink` option of [playground run](/playground%20run) or by setting environment variable `ENABLE_FLINK=1` in your shell. 

Once enabled, the CLI will ask if you need to download any connectors. Based on the response, you can download one or more connectors from Flink's [maven](https://repo.maven.apache.org/maven2/org/apache/flink/) repository. To skip the question (in a script or CI), set `FLINK_URL` to the jar(s) to download.

🐹 Flink UI and REST API are reachable using [http://127.0.0.1:18081](http://127.0.0.1:18081).

Then run Flink SQL and manage the jobs with [playground flink](/playground%20flink) (see the [Flink SQL with Kafka](https://github.com/vdesabou/kafka-docker-playground/tree/master/flink/flink-sql-kafka) example):

```bash
# one SQL client session: CREATE TABLE and the INSERT INTO that uses it go in the same call
playground flink sql << 'EOF'
CREATE TABLE orders (id INT, product STRING) WITH ('connector' = 'datagen', 'rows-per-second' = '1');
CREATE TABLE sink (id INT, product STRING) WITH ('connector' = 'print');
INSERT INTO sink SELECT * FROM orders;
EOF

playground flink list-jobs            # state, start time, duration, root cause of FAILED jobs
playground flink cancel --all         # or --job <id>
```

The same commands manage the statements of a **Confluent Cloud** Flink compute pool with `--environment ccloud` (the default after a ccloud example): see the [Flink SQL on Confluent Cloud](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/flink-sql-kafka) example and the [deep dive](/deep-dive-flink?id=_6-confluent-cloud-flink-environment-ccloud).

## 🔢 JMX Metrics

JMX metrics are available locally on those ports:

* broker: `10000` (`broker2`: `12000`, `broker3`: `13000` with multiple brokers)
* schema-registry: `10001`
* connect: `10002` (`connect2`: `10022`, `connect3`: `10032` with multiple connect workers)
* ksqldb-server: `10003`
* controller: `10005` (KRaft mode)
* zookeeper: `9999` (CP < 8 only)

For a digest instead of raw MBeans, one command per component, with ⚠️ on the values to look at:

| Component | Command |
| --- | --- |
| brokers, and the controllers (KRaft) | [playground broker metrics](/playground%20broker%20metrics) (`--topic <t>`, `--controller` for the controller section only, `--json`) |
| a connector, one column per task | [playground connector metrics](/playground%20connector%20metrics) (`--connector <c>`, `--watch 10s`, `--json`) |
| the connect workers | `playground connector metrics --worker` |
| Schema Registry | [playground schema metrics](/playground%20schema%20metrics) |
| ksqlDB | [playground ksqldb metrics](/playground%20ksqldb%20metrics) |

For the raw MBeans, use [playground get-jmx-metrics](/playground%20get-jmx-metrics). `--container` (`-c`) can be repeated (default is `connect`). Without a filter, it lists the JMX domains of the container: then `--domain` (`-d`) dumps one or several domains, `--mbean` (`-m`, repeatable) only the MBeans matching a name (a `*` is allowed in a value: `"kafka.server:type=ReplicaManager,*"`), and `--all` every MBean. `--open` (`-o`) saves the output to `/tmp/jmx_metrics-<container>.log` and opens it with your editor. It works with any container that exposes JMX (its port is read from the `*_JMX_PORT` environment variable of the container: `broker2`, `ksqldb-server`, `broker-us` in `mdc-*` environments…) and with the pods of `cfk`, and jmxterm runs inside the container: no local Java needed.

```bash
playground get-jmx-metrics -c connect                                          # the domains of the container
playground get-jmx-metrics -c connect -c broker --domain "kafka.server"
playground get-jmx-metrics -c broker --mbean "kafka.server:type=ReplicaManager,*"
playground get-jmx-metrics -c connect --all --open                             # everything, in your editor
```

Example (specifying domain):

```bash
$ playground get-jmx-metrics -c connect -d "kafka.connect kafka.consumer kafka.producer"
####### domain kafka.connect ########
…
####### domain kafka.consumer ########
…
```

The [observability deep dive](/deep-dive-observability.md) maps each support question to its metric.

## 📝 See properties file

Because the playground uses **[Docker override](/how-it-works?id=🐳-docker-override)**, not all configuration parameters are in the same `docker-compose.yml` file.

In order to easily see the end result properties file, you can use [playground container get-properties](/playground%20container%20get-properties) command

*Example:*

```bash
$ playground container get-properties -c connect
bootstrap.servers=broker:9092
config.providers.file.class=org.apache.kafka.common.config.provider.FileConfigProvider
config.providers=file
config.storage.replication.factor=1
config.storage.topic=connect-configs
connector.client.config.override.policy=All
consumer.confluent.monitoring.interceptor.bootstrap.servers=broker:9092
consumer.interceptor.classes=io.confluent.monitoring.clients.interceptor.MonitoringConsumerInterceptor
group.id=connect-cluster
internal.key.converter.schemas.enable=false
internal.key.converter=org.apache.kafka.connect.json.JsonConverter
internal.value.converter.schemas.enable=false
internal.value.converter=org.apache.kafka.connect.json.JsonConverter
key.converter=org.apache.kafka.connect.storage.StringConverter
log4j.appender.stdout.layout.conversionpattern=[%d] %p %X{connector.context}%m (%c:%L)%n
log4j.loggers=org.apache.zookeeper=ERROR,org.I0Itec.zkclient=ERROR,org.reflections=ERROR
offset.storage.replication.factor=1
offset.storage.topic=connect-offsets
plugin.path=/usr/share/confluent-hub-components/confluentinc-kafka-connect-http
producer.client.id=connect-worker-producer
producer.confluent.monitoring.interceptor.bootstrap.servers=broker:9092
producer.interceptor.classes=io.confluent.monitoring.clients.interceptor.MonitoringProducerInterceptor
rest.advertised.host.name=connect
rest.port=8083
status.storage.replication.factor=1
status.storage.topic=connect-status
topic.creation.enable=true
value.converter.schema.registry.url=http://schema-registry:8081
value.converter.schemas.enable=false
value.converter=io.confluent.connect.avro.AvroConverter
```

## ♻️ Re-create containers

As seen above, the configuration of a container is spread over several `docker-compose` files, and these files depend on environment variables set by the example.

So, to apply a change made to one of the `docker-compose` files without restarting the example from scratch, a plain `docker compose up -d` is not enough 😅!

Each run prints the [playground container recreate](/playground%20container%20recreate) command that re-creates the modified container(s) 🥳.

*Example:*

```bash
12:02:18 ℹ️ ✨ If you modify a docker-compose file and want to re-create the container(s), run cli command 'playground container recreate'
```

So you can modify one of the `docker-compose` files (in that case either [`environment/plaintext/docker-compose.yml`](https://github.com/vdesabou/kafka-docker-playground/blob/master/environment/plaintext/docker-compose.yml) or [`connect/connect-http-sink/docker-compose.plaintext.yml`](https://github.com/vdesabou/kafka-docker-playground/blob/master/connect/connect-http-sink/docker-compose.plaintext.yml)), and then run [playground container recreate](/playground%20container%20recreate) command:

```bash
playground container recreate
```

Only the containers whose definition changed (for example `connect` and `http-service-no-auth` after editing [`connect/connect-http-sink/docker-compose.plaintext.yml`](https://github.com/vdesabou/kafka-docker-playground/blob/master/connect/connect-http-sink/docker-compose.plaintext.yml)) are re-created, the others are left running.
