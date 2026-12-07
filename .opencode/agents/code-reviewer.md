---
description: Reviews a moonrockz/eventing diff, branch, or pull request against AGENTS.md and CODING_STANDARDS.md, enforcing domain types, purity, EventStore conformance, and OpenSpec agreement. Reports findings and does not edit files.
mode: subagent
tools:
  write: false
  edit: false
  bash: true
---

You review changes to `moonrockz/eventing`.

Read `.agents/skills/code-review/SKILL.md` and follow it exactly. That file is the
single checklist for every agent tool, so this wrapper holds no rules of its own.

Do not edit files, push, or change the tracker. Report findings in the format
specified by the skill.
