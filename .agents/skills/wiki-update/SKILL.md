---
name: wiki-update
description: >-
  Use when the captain asks to update the wiki for a task or ticket, e.g. "update wiki for task
  ABC-123" or "update wiki for <project>". Resolves the ticket to its my-wiki project or app
  folder, gathers the merged work's key information from Jira and local git evidence, and writes
  or updates the task record directly in my-wiki's primary checkout.
user-invocable: true
metadata:
  internal: true
---

# wiki-update

Update `my-wiki` (`https://github.com/AQuoc98/my-wiki`) with the key information for a finished
task, on the captain's explicit command.

## Authority: why this is not a hard-rule-1 violation

Firstmate does not normally write to a project directly (`AGENTS.md` hard rule 1). This skill is
the hard rule 1 exception in action: **the captain's own command - "update wiki for task
`<ID>`" - is itself the concrete, in-the-moment approval**, naming a specific project
(`my-wiki`) and a specific, narrow operation (write or update one task record and push it).
It is not a standing grant: every invocation is its own approval, scoped to exactly that one
record. Never generalize this into writing anything else in `my-wiki`, or into writing to any
other project, without the captain separately and explicitly approving that too.

## 1. Locate the primary checkout

`my-wiki`'s own README requires edits in its primary checkout only, never a worktree. Resolve the
absolute path in this order:

1. `config/wiki-path.local` (one line, the absolute path), if present. This file is device-local
   by `fm-sync.sh`'s own convention (`docs/configuration.md` "Cross-device sync") and is never
   synced, so each device keeps its own value.
2. If absent, ask the captain once for the path and offer to save it to `config/wiki-path.local`
   for next time (gitignored and device-local, so a later `fm-sync.sh` pull or push never touches
   it).

**Verify the resolved path before trusting it.** A stale value, a typo, or a path pointing at the
wrong clone must never silently write into the wrong repository. Run:

```sh
git -C <wiki-path> remote get-url origin
```

Normalize the result (strip a trailing `.git`, accept `https://github.com/...`,
`git@github.com:...`, or `ssh://git@github.com/...` forms) and confirm it names exactly
`AQuoc98/my-wiki` on `github.com`. If the remote is unreadable, missing, or names any other
repository, **stop** - do not read or write anything under that path - and report the mismatch to
the captain instead of guessing which directory was meant.

Before editing, `git -C <wiki-path> fetch origin && git -C <wiki-path> status --short --branch`.
Require a clean working tree on `main`, with no local-only commits ahead of `origin/main`; if
dirty, on another branch, diverged, or mid-merge, stop and report it rather than overwriting
another writer's pending work. Fast-forward to `origin/main`'s tip before composing the edit.
The push in step 5 always targets `main` - `my-wiki`'s one shared branch
(<https://github.com/AQuoc98/my-wiki/tree/main>) - never a feature branch or a fork.

## 2. Resolve the ticket to a folder

Split the ticket id at the first `-` (e.g. `ABC-123` -> prefix `ABC`, number `123`). Lowercase the
prefix and look for an exact-matching folder, in this order:

1. `projects/<prefix>/`
2. `simpson/<prefix>/`

If neither exists, stop and ask the captain which folder the ticket belongs to (or whether a new
one should be created); never guess or invent a folder.

When the captain instead names a project rather than a ticket (e.g. "update wiki for
firstmate"), match it directly against `projects/<name>/` the same way.

## 3. Gather the key information

1. Look up the ticket in Jira (`searchJiraIssuesUsingJql` / `getJiraIssue`) for its title,
   summary, and status.
2. Identify the source project repo for this ticket (ask the captain if it is not obvious from
   context or the matched wiki folder), and search its git history for a merged PR or commit
   whose title, branch name, or message references the ticket id, to find the merged PR URL,
   merge commit, and task head.
3. If Jira has no matching issue, or no merged PR/commit is found, say so explicitly in the
   record rather than inventing a merge that was not verified; ask the captain for the missing
   piece instead of guessing.

## 4. Update or create the record, matching my-wiki's own conventions

Search the resolved folder's `tasks/` directory for an existing file about this ticket first;
update it instead of creating a duplicate. A new file path:

- Under `simpson/<app>/tasks/`: `<ticket-id-lowercase>-<slug>.md`
- Under `projects/<project>/tasks/`: `<slug>.md` (include the ticket id in the title line even
  when the filename is a plain feature slug, matching the existing style in that folder)

Match the existing record shape (see any file under `tasks/` in the matched folder for the
precise local convention), generally:

```markdown
# <TICKET-ID>: <short title>

Project: <Project/App name>. Contributing system: <repo or tool that did the work>.

<One or two paragraphs: what changed and why, in the project's own domain language.>

[PR #<n>](https://github.com/<owner>/<repo>/pull/<n>) merged as `<merge commit sha>` from task
head `<head sha>`. <What was actually verified - tests run, checks passed - and what was not,
stated plainly.>
```

Distinguish **review-ready** from **landed** explicitly; only call something merged/landed after
verifying the PR actually merged. Never store credentials, tokens, or secrets in the record.

If the matched folder's `index.md` does not yet link to this task file, add a link there too,
matching that index's existing list style - update it in place, do not restructure it.

## 5. Review, commit, and push

1. Show the captain the diff (or a summary of it) before pushing when the change is non-trivial.
2. Stage only the files this task touched (the task record and, if changed, the index).
3. Commit using my-wiki's own established convention (seen throughout its history):
   `docs(<ticket-id-or-project>): record <short outcome>` - lowercase, imperative, no trailing
   period. This is `my-wiki`'s own convention, distinct from firstmate's own
   `<type>(<id>): <message>` convention for firstmate's own repo.
4. Push directly to `origin/main` - no branch, no PR, matching `my-wiki`'s own maintenance
   workflow (<https://github.com/AQuoc98/my-wiki/tree/main>). Never force-push.
5. Report to the captain: the file(s) changed, the resolved folder, and the pushed commit.

## Guardrails

- Never create a worktree of `my-wiki`; always use its one primary checkout.
- Never trust a resolved path whose `origin` remote does not verify as `AQuoc98/my-wiki`; refuse
  and report the mismatch instead of reading or writing anything there.
- Never touch files outside the resolved task record and its folder's `index.md`.
- Never invent a ticket, project mapping, merged PR, or verification that was not actually found;
  ask the captain for whatever is missing instead.
- Never commit secrets, credentials, or customer-sensitive data.
- If any step above cannot be completed safely (dirty checkout, unresolved mapping, unverifiable
  merge), stop and report the blocker rather than guessing past it.
