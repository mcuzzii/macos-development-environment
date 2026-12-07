# Minimalist Docker-Based Development Environment for macOS

This guide covers a way to set up a minimal Docker-based development envrionment on macOS with VS Code and `git`, which avoids virtually all unnecessary package installations on the host macOS, ensuring storage efficiency and host-side cleanliness throughout the developer life cycle.

This is motivated by inconveniences encountered when working with Apple-supported developer toolchains in macOS: individual tools cannot be installed independently, and are often bundled together in large installations even when the developer intends only to use a single tool. This development environment hands all control to the developer, and provides a conceptually sound and practically manageable interface to cleanly work with containers instead of host-side dependencies for all projects, whereas the host-side container management stack is deliberately made to be minimal and static. That said, the setup below is meant to be accomplished **only once**, preferably on a newly-reset or freshly installed macOS.

The architecture is composed of three layers: the host OS, a Linux virtual machine (VM), and the developer projects.
```
macOS (host OS)
└───Alpine Linux VM (container and repository management)
    ├───Project 1 (repo + containers)
    ├───Project 2
    └───...
```
On the host macOS, only Lima (`limactl`, a Linux VM provisioner) is installed. Container and repository management tools such as `docker` and `git` are installed inside the Linux VM, while the individual projects' dependencies are to be kept exclusively within `docker` containers.

The intermediary Alpine Linux VM is necessary to run a minimal installation of `docker` that uses only its command line interface (since macOS requires the full Docker Desktop application), a minimal installation of `git` (since macOS offers no workaround for `git` other than installing all the Command Line Tools), and the choice of Alpine is motivated by its minimalist design.

Note however that the Alpine Linux VM provisioned by Lima is not bare-bones Alpine Linux; it contains dependencies required by Lima, which is roughly a ~120 MB cost for the ease of use that Lima provides.

Every developer project therein must therefore be adjusted to function exclusively within `docker` containers; however, the project repositories themselves are allowed to remain on the macOS file system; the Linux VM operates on a file system mount on a `~/Dev` directory, designed to store all local project repositories.

As mentioned earlier, this guide is designed with VS Code as the IDE of choice. However, all the steps in the following guide up until the SSH setup apply in every other use case.

## Setup

### Lima Installation

On a fresh macOS installation, install Lima manually through the binary.

```zsh
sh -s <<'SCRIPT' && export PATH="/usr/local/bin:$PATH" && hash -r && limactl --version
set -e

LIMA_VERSION="2.3.0"
case "$(uname -m)" in
  arm64)  ARCH="arm64" ;;
  x86_64) ARCH="x86_64" ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cd "$TMP"

LIMA_URL="https://github.com/lima-vm/lima/releases/download/v${LIMA_VERSION}"
curl -fLO "$LIMA_URL/lima-${LIMA_VERSION}-Darwin-${ARCH}.tar.gz"
curl -fL "$LIMA_URL/SHA256SUMS" -o lima.sha256
grep "lima-${LIMA_VERSION}-Darwin-${ARCH}.tar.gz" lima.sha256 | shasum -a 256 -c -

mkdir lima
tar -xzf "lima-${LIMA_VERSION}-Darwin-${ARCH}.tar.gz" -C lima
sudo mkdir -p /usr/local
sudo cp -R lima/bin lima/libexec lima/share /usr/local/
SCRIPT
```

### Create an Alpine Linux VM

Write a Lima image template into `~/Dev/alpine.yaml` that will be used for building the Alpine Linux VM. The VM will mount the `~/Dev` directory, where all project repositories are managed.

```zsh
mkdir -p ~/Dev
cat > ~/Dev/alpine.yaml <<'EOF'
minimumLimaVersion: 2.0.0
base:
- template:_images/alpine-3.24
containerd:
  system: false
  user: false
mounts:
- location: "~/Dev"
  writable: true
EOF
```

Now, build and start the VM with:

```zsh
limactl start --name=alpine ~/Dev/alpine.yaml
```

Delete the download cache and enter the VM:

```zsh
limactl prune
limactl shell alpine
```

### Install Docker, Docker Compose, and Git

Within the shell provided by the Alpine Linux VM:

```ash
sudo apk update
sudo apk add git docker-engine docker-cli docker-cli-compose docker-openrc
```

Set your git credentials by running this script within the VM:

```ash
sh -s <<'SCRIPT'
set -e
trap 'stty echo </dev/tty 2>/dev/null' EXIT

printf 'GitHub username: ' >/dev/tty;  read -r GH_USER  </dev/tty
printf 'Commit name: '     >/dev/tty;  read -r GIT_NAME </dev/tty
printf 'Commit email: '    >/dev/tty;  read -r GIT_MAIL </dev/tty
printf 'GitHub PAT (hidden): ' >/dev/tty
stty -echo </dev/tty
read -r GH_PAT </dev/tty
stty echo </dev/tty
printf '\n' >/dev/tty

git config --global user.name "$GIT_NAME"
git config --global user.email "$GIT_MAIL"
git config --global credential.helper store
git config --global credential."https://github.com".username "$GH_USER"

umask 077
CRED="$HOME/.git-credentials"
touch "$CRED"
grep -v '@github\.com$' "$CRED" > "$CRED.tmp" || true
printf 'https://%s:%s@github.com\n' "$GH_USER" "$GH_PAT" >> "$CRED.tmp"
mv "$CRED.tmp" "$CRED"

echo "name:  $(git config --global user.name)"
echo "email: $(git config --global user.email)"
SCRIPT
```

This script can be rerun to rotate an expired PAT.

### Set Up Docker Daemon to Start Automatically

```ash
sudo rc-update add docker default
sudo rc-service docker start
sudo addgroup $USER docker
exit
```

Now from the macOS terminal, restart the VM to apply the changes.

```zsh
limactl stop alpine
limactl start alpine
```

### SSH Setup

Now, one can simply run `limactl shell alpine` and work in VS Code with its shell to run `docker`, `docker compose`, and `git`. However, VS Code is installed in the host macOS; therefore, it cannot directly access `git` installed within the VM for source control functionalities. This can be achieved by opening a remote VS Code window connected to the VM, through the following instructions.

On the macOS terminal, run the following to add the VM's SSH config.

```zsh
mkdir -p ~/.ssh && touch ~/.ssh/config
grep -qxF 'Include ~/.lima/alpine/ssh.config' ~/.ssh/config || {
  TMP="$(mktemp)"
  printf 'Include ~/.lima/alpine/ssh.config\n\n' | cat - ~/.ssh/config > "$TMP" && mv "$TMP" ~/.ssh/config
}
chmod 600 ~/.ssh/config
```

Now, connect to the VM's shell:

```zsh
limactl shell alpine
```

Configure how VS Code sets up remote windows connected to the VM:

```ash
sh -s <<'SCRIPT'
HOST_HOME="/Users/$(id -un)"
DIR="$HOST_HOME/Dev"
[ -d "$DIR" ] || DIR="$HOST_HOME"

SETTINGS_DIR="$HOME/.vscode-server/data/Machine"
SETTINGS="$SETTINGS_DIR/settings.json"
WRAP="$HOME/.local/bin/vscode-ash"

mkdir -p "$SETTINGS_DIR" "$HOME/.local/bin"
[ -f "$SETTINGS" ] && cp "$SETTINGS" "$SETTINGS.bak"

cat > "$WRAP" <<EOF
#!/bin/ash
DIR="$DIR"
case "\$PWD/" in
  "\$DIR"/*) ;;
  *) cd "\$DIR" 2>/dev/null || cd ;;
esac
exec /bin/ash "\$@"
EOF
chmod +x "$WRAP"

cat > "$SETTINGS" <<EOF
{
  "terminal.integrated.shellIntegration.enabled": false,
  "terminal.integrated.defaultProfile.linux": "ash",
  "terminal.integrated.profiles.linux": {
    "ash": { "path": "$WRAP", "overrideName": true }
  },
  "files.dialog.defaultPath": "$DIR"
}
EOF

cat "$SETTINGS"
SCRIPT
```

This configures file system navigation and terminal behavior on the remote windows simply to prioritize convenience.

Finally, on VS Code, connect to the VM by opening a remote window connected to `lima-alpine`.

## Usage Notes

To start a development session, one can simply run
```zsh
limactl start alpine
```
on the macOS host terminal (on a local VS Code window) before connecting a remote window to the Linux VM, and doing all developer work there. Once done, one can exit the remote window by closing the remote connection, which brings back the local window, wherein one can run
```zsh
limactl stop alpine
```
to end the session.

Keep all local repositories in the `~/Dev` folder to make the most of the convenience from the file mount, and make sure that all project-specific execution and processes are bound to `docker` containers. This is to ensure that the Linux VM's already existing `apk` packages are left untouched (static), keeping the development environment clean.

Project-specific environments are to be viewed as disposable, since `docker` already provides a straightforward interface to easily create and delete containers, images, volumes, and networks. This is in line with the general idea that project dependencies change easily throughout the development cycle, whereas the host-side stack such as command line utilities and container and repository management tools rarely ever change, hence why software that rests on the host and the VM are meant to remain static.

One may also think about installing extensions in VS Code either on the host macOS or within the Alpine Linux VM through a remote window. Be aware however that the installation destinations differ between the host and the VM for extensions, so it is best to choose either one to ensure host-side cleanliness. Using SSH already installs the Remote SSH extensions on the host macOS, so one might mistakenly choose to install all extensions there for the sake of consistency; however, these extensions are not visible from the Linux VM, so they cannot be applied when working in the remote Linux environment. It is therefore recommended to install all subsequent extensions in the remote environment.