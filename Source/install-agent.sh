#!/bin/zsh -f
set -eu
base=${0:A:h}
cli="$base/diskmate"
skills="${CODEX_HOME:-$HOME/.codex}/skills"
skill="$skills/diskmate"
link="$HOME/.local/bin/diskmate"
source_skill="$base/diskmate-skill/diskmate"
[[ -x "$cli" && -f "$source_skill/SKILL.md" ]] || { echo '请运行已安装应用内的 install-agent.sh' >&2; exit 1; }
command -v codex >/dev/null || { echo '找不到 codex CLI' >&2; exit 1; }
ensure_link() {
    local dest="$1" src="$2"
    if [[ -e "$dest" || -L "$dest" ]]; then
        [[ -L "$dest" && "$(readlink "$dest")" == "$src" ]] || { echo "已有其他文件，未覆盖 $dest" >&2; exit 1; }
    fi
}
ensure_link "$link" "$cli"
ensure_link "$skill" "$source_skill"
if existing=$(codex mcp get diskmate --json 2>/dev/null); then
    current=$(print -r -- "$existing" | plutil -extract transport.command raw -o - -)
    argument=$(print -r -- "$existing" | plutil -extract transport.args.0 raw -o - -)
    [[ "$current" == "$cli" && "$argument" == mcp ]] || { echo '已有其他 diskmate 配置，未覆盖' >&2; exit 1; }
else
    # Generate in an isolated home. Rewriting the live server table through
    # "mcp add" can normalize or discard unrelated fields from other clients.
    confdir="${CODEX_HOME:-$HOME/.codex}"
    config="$confdir/config.toml"
    mkdir -p "$confdir"
    umask 077
    scratch=$(mktemp -d "$confdir/.diskmate.XXXXXXXX")
    trap 'rm -rf "$scratch"' EXIT
    mkdir "$scratch/new" "$scratch/check"
    CODEX_HOME="$scratch/new" codex mcp add diskmate -- "$cli" mcp >/dev/null
    [[ ! -L "$config" && ( ! -e "$config" || -f "$config" ) ]] || { echo '配置文件路径异常，未修改' >&2; exit 1; }
    if [[ -f "$config" ]]; then
        cp -p "$config" "$scratch/original"
        cp -p "$config" "$scratch/check/config.toml"
    fi
    { print; cat "$scratch/new/config.toml"; } >> "$scratch/check/config.toml"
    CODEX_HOME="$scratch/check" codex mcp get diskmate --json >/dev/null
    if [[ -f "$scratch/original" ]]; then
        cmp -s "$config" "$scratch/original" || { echo '配置文件已变化，请重新安装' >&2; exit 1; }
        mv "$scratch/check/config.toml" "$config"
    else
        ln "$scratch/check/config.toml" "$config"
    fi
fi
mkdir -p "$HOME/.local/bin" "$skills"
[[ -L "$link" ]] || ln -s "$cli" "$link"
[[ -L "$skill" ]] || ln -s "$source_skill" "$skill"
"$link" status
