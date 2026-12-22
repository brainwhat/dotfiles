# Dotfiles agent instructions

This repository is chezmoi source state (`chezmoi source-path`, normally
`~/.local/share/chezmoi`). Managed files live at their rendered paths under
`$HOME`; a live path is not a Git working tree.

## Editing

- Prefer `chezmoi edit --apply <target>`, or edit the source. Before applying,
  inspect `chezmoi status`, `chezmoi diff --no-pager`, and
  `chezmoi apply --dry-run --verbose`.
- Pre-existing source changes and destination differences are user work. Never
  apply over, discard, stage, or commit them.
- If a live file was edited directly, review it, then `chezmoi re-add` it. For
  templates use `chezmoi merge`; `re-add` does not work with them.
- chezmoi also reads untracked source files. Keep caches, logs, databases,
  generated files, and authentication state out of the source directory.
- On a new machine, inventory and preserve existing dotfiles, and review the
  diff and a dry run before the first apply.

## Public repository

Never commit secrets, credentials, tokens, private keys, machine identities,
authentication state, or private Codex/Claude session data. Inspect every new
file before publishing it.

## Remote access

The only permitted remote is the SSH alias `ITGlobal_dev` with user `admin`.
Use no other alias, hostname, or address, for any purpose, unless the user
expands the scope in the current task. Before connecting, confirm the user with
`ssh -G ITGlobal_dev`; if it is not `admin`, stop and report the mismatch.

## Publish and deploy

After changing a tracked configuration file, finish by publishing and deploying
it, unless the user says not to:

1. Validate the rendered configuration with chezmoi and a program-specific
   check.
2. Record `git status --short`, `chezmoi status`, and `chezmoi diff --no-pager`.
3. Commit only the task's source files on the current branch and push to
   `origin`.
4. On `ITGlobal_dev`, record the same source and destination state, then pull
   without applying and review:

   ```sh
   ssh ITGlobal_dev 'chezmoi git pull -- --rebase --autostash'
   ssh ITGlobal_dev 'chezmoi diff --no-pager'
   ```

5. Confirm that the remote source reached the pushed commit and that its dirty
   and untracked files survived. If the diff includes pre-existing user changes,
   preserve or merge them before continuing.
6. Validate the rendered remote configuration, then apply and verify:

   ```sh
   ssh ITGlobal_dev 'chezmoi apply && chezmoi verify'
   ```

7. Reload the affected program there if it supports safe live reload. Otherwise
   say whether a new shell, tab, session, or process is required.

If any step fails, stop and report the exact failure. Do not force-push, reset,
or overwrite local changes.
