# Neovim

`<leader>gy` copies a GitHub link to the current line. Requires Git and an
authenticated GitHub CLI (`gh auth login`). The lookup runs asynchronously.

- Links to the repository's default branch if its file matches the buffer,
  including when you're on a PR and the file is unchanged.
- Otherwise, links to the PR's latest published commit, or to local `HEAD` when
  there is no open PR, provided the published file matches the buffer.
- Detached checkouts (including Jujutsu) look up PRs by commit instead of branch.
- Refuses to copy if the buffer differs from the published file, preventing
  incorrect line numbers for unpublished edits. Save and push, then try again.

File comparisons use local Git objects and remote-tracking refs when available;
these reflect your last fetch or push. The command never fetches automatically.
The default-branch path skips PR lookups. Repository metadata and PR lookups are
cached for one minute, with PR lookups also keyed by local `HEAD`. Missing local
objects fall back to cached GitHub API reads. URLs are generated locally.
With local objects available, the first copy needs only a repository metadata
lookup (plus a PR lookup for changed files); repeated copies need no HTTP calls
until the cache expires. To clear the cache immediately:

```vim
:lua require("github_link").clear_cache()
```

Uses the buffer's repository, including worktrees and GitHub Enterprise. In a
clone with multiple GitHub repositories, use `gh repo set-default` to select one.

Run the focused tests from the dotfiles root:

```sh
nvim --headless -u NONE -i NONE -n -l nvim/tests/github_link.lua
```
