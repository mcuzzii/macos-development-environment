# Minimalist Docker-Based Development Environment for macOS

This guide covers a way to set up a minimal development environment on macOS with VS Code, git, Docker, and Kubernetes, which avoids virtually all unnecessary package installations on the host macOS, ensuring storage efficiency and host-side cleanliness throughout your developer workflow.

This is motivated by inconveniences encountered when working with some standard toolchains. For instance, the standard way of installing git on macOS requires installing Xcode Command Line Tools, which consumes at least 2GB of disk space. This is wasteful if you plan only to use git (as is the case for our goal to use Docker for project-specific software), for which a minimal ~4.8MB stand-alone installation covered in this guide already suffices for everyday use. Moreover, Linux VMs conventionally used by tools like Colima to run the Docker Engine rely on Ubuntu or other conventional Linux OSs, when more minimal options exist that can bring more disk space savings.

The architecture is composed of three layers: the host OS, a Linux virtual machine (VM), and the developer projects.
```
macOS (editor + container and repository management CLIs)
└───Alpine Linux VM (Docker Engine)
    ├───Project 1 (repository + containers)
    ├───Project 2
    └───...
```
Host-side macOS installations include only Lima (a Linux VM provisioner for macOS used for Docker Engine), VS Code (and VS Code extensions), git, Docker CLI (optionally with Docker Compose and/or Docker Buildx), and Kubernetes (optionally with Helm) if necessary. That said, only the code editor and container and repository management tools live on the host macOS, while the individual projects' dependencies are to be kept exclusively within Docker containers. An Alpine Linux VM is chosen as opposed to Ubuntu or other conventional operating systems for its minimalist design. Note however that the Alpine VM provisioned by Lima is not bare-bones Alpine Linux; it contains dependencies required by Lima, which is roughly a ~120 MB cost for the ease of use that Lima provides.

Every developer project therein must therefore be adjusted to function exclusively within Docker containers; however, the project repositories themselves live on the macOS file system.

This guide is best suited for a fresh macOS installation, although following it does not break anything in case you don't want to clean your macOS—just that this supposed minimal setup would sit on top of what already lives on your macOS, so duplicate installations of certain tools are possible.

## Setup

### Preparing the Installations Directory

This guide installs host-level executables in `~/.local/bin`, instead of macOS's protected `/usr` directory. This is so that installations do not require administrator privileges, and that macOS's protected directories remain untouched by the largely custom methods designed for this guide. The host-level executables will be installed directly through binary releases instead of package managers like Homebrew or MacPorts, to maintain explicit control over what gets installed, since package managers may implicitly install dependencies that you may never need.

Create the installations directory:

```zsh
(
TARGET="$HOME/.local/bin"
CURRENT="$(env -i HOME="$HOME" TERM="$TERM" zsh -lic 'print -r -- $PATH' 2>/dev/null | tail -n 1)"
case ":$CURRENT:" in
  *":$TARGET:"*) ;;
  *) echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc ;;
esac
)
source ~/.zshrc
```

This also appends `~/.local/bin` to `PATH` for every terminal session, so that all user-installed executables become recognized commands in the terminal. 

### Lima Installation

Next, install Lima manually through the binary.

```zsh
sh -s <<'SCRIPT' && limactl --version
set -e

TAG="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/lima-vm/lima/releases/latest | sed 's#.*/##')"
LIMA_VERSION="${TAG#v}"
echo "Latest Lima: ${LIMA_VERSION}"

case "$(uname -m)" in
  arm64)  ARCH="arm64" ;;
  x86_64) ARCH="x86_64" ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cd "$TMP"

FILE="lima-${LIMA_VERSION}-Darwin-${ARCH}.tar.gz"
LIMA_URL="https://github.com/lima-vm/lima/releases/download/${TAG}"
curl -fLO "$LIMA_URL/$FILE"
curl -fL "$LIMA_URL/SHA256SUMS" -o lima.sha256
grep "$FILE" lima.sha256 | shasum -a 256 -c -

mkdir lima
tar -xzf "$FILE" -C lima

MANIFEST_DIR="$HOME/.local/share/lima-install"
mkdir -p ~/.local/bin
mkdir -p "$MANIFEST_DIR"
( cd lima && find bin libexec share -mindepth 1 \( -type f -o -type l -o -type d \) | LC_ALL=C sort ) > "$TMP/manifest.txt"

cp -R lima/bin lima/libexec lima/share "$HOME/.local/"
cp "$TMP/manifest.txt" "$MANIFEST_DIR/manifest.txt"
echo "$LIMA_VERSION" > "$MANIFEST_DIR/version.txt"
echo "Recorded $(wc -l < "$MANIFEST_DIR/manifest.txt") entries in $MANIFEST_DIR/manifest.txt"
SCRIPT
```

This can be run to make a fresh installation or to update `limactl`. When updating, however, you must first uninstall the existing installation with the following command:

```zsh
(
VM=default
M="$HOME/.local/share/lima-install/manifest.txt"

export PATH="$HOME/.local/bin:$PATH"
export DOCKER_HOST="unix://$HOME/.lima/$VM/sock/docker.sock"

if command -v limactl >/dev/null 2>&1 && [ -f "$M" ]; then

  if [ "$(limactl list --format '{{.Status}}' "$VM" 2>/dev/null)" = "Running" ]; then
    if command -v docker >/dev/null 2>&1; then
      docker ps -q --filter label=io.x-k8s.kind.cluster | xargs docker stop -t 180
      if docker compose version >/dev/null 2>&1; then
        docker compose ls -q | xargs -I{} docker compose -p {} stop -t 180
      fi
      docker ps -q | xargs docker stop -t 180
    fi
    limactl stop "$VM" || limactl stop -f "$VM"
  fi

  limactl prune

  while IFS= read -r f; do
    p="$HOME/.local/$f"
    if [ -d "$p" ] && [ ! -L "$p" ]; then :; else rm -f "$p"; fi
  done < "$M"

  OTHERS="$(mktemp)"
  find "$HOME/.local/share" -mindepth 2 -maxdepth 2 -name manifest.txt ! -path "$M" \
    -exec cat {} + > "$OTHERS" 2>/dev/null

  LC_ALL=C sort -r "$M" | while IFS= read -r f; do
    p="$HOME/.local/$f"
    [ -d "$p" ] && [ ! -L "$p" ] || continue

    if awk -v d="$f" '$0 == d || index($0, d "/") == 1 { found = 1 } END { exit !found }' "$OTHERS"; then
      continue
    fi

    find "$p" -maxdepth 1 -name .DS_Store -type f -delete 2>/dev/null
    rmdir "$p" 2>/dev/null || true
  done
  rm -f "$OTHERS"

  rm -f "$M" "$HOME/.local/share/lima-install/version.txt"
  find "$HOME/.local/share/lima-install" -maxdepth 1 -name .DS_Store -type f -delete 2>/dev/null
  rmdir "$HOME/.local/share/lima-install" 2>/dev/null || true
fi
)
```

Once uninstalled, the installation command above can be re-run for a fresh installation of `limactl`. The VM 

### Create an Alpine Linux VM

Create an Alpine Linux VM to run the Docker Engine.

```zsh
mkdir -p ~/Dev
limactl create --name=default template:alpine \
  --set '.portForwards += [{"guestSocket": "/var/run/docker.sock", "hostSocket": "{{.Dir}}/sock/docker.sock"}]' \
  --set '.mounts = [{"location": "~/Dev", "writable": true}]'
limactl start
```

Delete the download cache and enter the VM shell.

```zsh
limactl prune
lima
```

### Install Docker, Docker Compose, and Git

To install `git`, proceed to Github Actions on this repository, and open `Build minimal git` among the workflow runs. The workflow already contains pre-built `git` artifacts (version `2.47.1`) for Intel (`x64`) and Apple Silicon (`arm64`) macOS installations; however, if 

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

Now from the macOS terminal, override the `DOCKER_HOST` environment variable so the macOS Docker CLI knows to look for the socket that connects to the Linux VM's Docker Engine.

```zsh
(
TARGET="unix://$HOME/.lima/default/sock/docker.sock"
CURRENT="$(env -i HOME="$HOME" TERM="$TERM" zsh -lic 'print -r -- $DOCKER_HOST' 2>/dev/null | tail -n 1)"
[ "$CURRENT" = "$TARGET" ] || echo 'export DOCKER_HOST="unix://$HOME/.lima/default/sock/docker.sock"' >> ~/.zshrc
)
source ~/.zshrc
```


Restart the VM to apply the changes.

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