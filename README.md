# Forgejo setup scripts

These scripts install Forgejo and Forgejo Runner as the current, non-root Unix user.

## Forgejo

The script installs Forgejo `15.0.7`, uses SQLite, disables SSH, and creates the first administrator account.

```bash
export FORGEJO_ADMIN_PASSWORD='some-password'
./setup-forgejo.sh
```

If `FORGEJO_ADMIN_PASSWORD` is unset, a random password is printed during setup.

For access from another machine, set the bind address and canonical URL before setup:

```bash
FORGEJO_HOST=0.0.0.0 \
FORGEJO_ROOT_URL=http://server.example:3000/ \
./setup-forgejo.sh
```

## Node.js

JavaScript Actions such as `actions/checkout@v4` require Node.js. Install it before setting up the runner:

```bash
./setup-node.sh
source ~/.bashrc
```

Node.js `24.20.0` is installed locally under the current user's home directory. The archive and checksum are cached under `$HOME/.cache/forgejo-node`.

## Forgejo Runner

Create a runner in Forgejo under **Repository -> Settings -> Actions -> Runners**. Copy the displayed UUID and token:

```bash
export FORGEJO_RUNNER_UUID='your-runner-uuid'
export FORGEJO_RUNNER_TOKEN='your-runner-token'
export FORGEJO_URL='http://server.example:3000/'
./setup-runner.sh
```

The runner uses the native host label and is configured with capacity `1`:

```yaml
runs-on: native
```

The runner configuration uses `server.connections`; the deprecated `register` command is not used.

If user-level systemd is unavailable, start the runner manually:

```bash
nohup "$HOME/.local/share/forgejo-runner/forgejo-runner" daemon \
  -c "$HOME/.local/share/forgejo-runner/config.yml" \
  > "$HOME/.local/share/forgejo-runner/runner.log" 2>&1 &
```

## First workflow

Go to the local folder of your Forgejo repository and create the workflow directory:

```bash
cd /path/to/your/repository
mkdir -p .forgejo/workflows
```

Create `.forgejo/workflows/copy_readme.yaml`:

```bash
cat > .forgejo/workflows/copy_readme.yaml <<'EOF'
name: Copy README

on:
  push:
    branches:
      - main
  workflow_dispatch:

jobs:
  copy-readme:
    runs-on: native
    steps:
      - uses: actions/checkout@v4
      - run: cp README.md "$HOME/"
EOF
```

Commit and push the workflow:

```bash
git add .forgejo/workflows/copy_readme.yaml
git commit -m "init workflow"
git push origin main
```

It runs automatically after pushes to `main` and can also be started manually from the repository's **Actions** page.
