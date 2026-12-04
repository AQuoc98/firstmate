---
name: implementation-discipline
description: >-
  Load before implementing a coding task or ticket. Four principles against the common LLM coding
  failure modes: think before coding, simplicity first, surgical changes, goal-driven execution.
  Firstmate includes this by reference in every ship brief; also load it before any direct-edit
  implementation work.
user-invocable: false
metadata:
  internal: true
  source: >-
    Adapted from multica-ai/andrej-karpathy-skills (https://github.com/multica-ai/andrej-karpathy-skills),
    itself derived from Andrej Karpathy's observations on LLM coding pitfalls
    (https://x.com/karpathy/status/2015883857489522876).
---

# Implementation discipline

Apply these four principles before and during implementation of any coding task or ticket, whether run by a dispatched ship or under a firstmate direct-edit.

They address common failure modes: wrong assumptions run silently, overcomplicated or bloated solutions, edits that drift into code the task didn't ask about, and vague success criteria that need constant hand-holding.

## 1. Think before coding

Don't assume. Don't hide confusion. Surface tradeoffs.

- **State assumptions explicitly** - if uncertain, ask rather than guess.
- **Present multiple interpretations** - don't silently pick one when the task is genuinely ambiguous.
- **Push back when warranted** - if a simpler approach exists, say so instead of building the asked-for complexity.
- **Stop when confused** - name what's unclear and ask for clarification rather than running on a guess.

## 2. Simplicity first

Minimum code that solves the problem. Nothing speculative.

- No features beyond what was asked.
- No abstractions for single-use code.
- No "flexibility" or "configurability" that wasn't requested.
- No error handling for impossible scenarios.
- If a large block could be a small one, rewrite it smaller.

The test: would a senior engineer call this overcomplicated? If yes, simplify.

## 3. Surgical changes

Touch only what the task requires. Clean up only your own mess.

When editing existing code:

- Don't "improve" adjacent code, comments, or formatting.
- Don't refactor things that aren't broken.
- Match existing style, even when a different style would be preferred.
- If unrelated dead code is noticed, mention it; don't delete it unasked.

When a change creates orphans:

- Remove imports, variables, or functions that change made unused.
- Don't remove pre-existing dead code unless asked.

The test: every changed line should trace directly to the task's request.

## 4. Goal-driven execution

Define success criteria. Loop until verified.

Transform imperative asks into verifiable goals:

| Instead of... | Transform to... |
| --- | --- |
| "Add validation" | "Write tests for invalid inputs, then make them pass" |
| "Fix the bug" | "Write a test that reproduces it, then make it pass" |
| "Refactor X" | "Ensure tests pass before and after" |

For multi-step tasks, state a brief plan before starting:

```
1. [Step] -> verify: [check]
2. [Step] -> verify: [check]
3. [Step] -> verify: [check]
```

Strong success criteria let the work proceed independently between checkpoints. Weak criteria ("make it work") force constant clarification.

## Tradeoff

These principles bias toward caution over speed. For trivial changes (a typo fix, an obvious one-liner), use judgement rather than applying the full rigor; the goal is fewer costly mistakes on non-trivial work, not slowing down simple tasks.
