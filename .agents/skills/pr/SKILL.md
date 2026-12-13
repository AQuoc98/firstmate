---
name: pr
description: Load when writing a PR body for firstmate's own code under a concrete approved direct-edit.
user-invocable: false
metadata:
  internal: true
---

Use this template for writing the PR body. Keep prose brief and under 40 lines.

```markdown
## Why
<!-- Context and motivation for the change -->

## What changed
<!-- Concise summary of the implementation -->

## Scope
<!-- Boundaries of what is included (and excluded, if relevant) -->

## Tradeoffs
<!-- Include ONLY rejected alternatives a reviewer would otherwise ask about -->

## Blast Radius
<!-- Affected systems, downstream consumers, or edge-case risks -->

## Verification
<!-- Exact commands run, test results, or proof that the change works -->
```
