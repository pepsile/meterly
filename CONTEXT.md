# Domain Glossary

## Tool Usage

- **Tool**: An AI coding application whose locally persisted model activity is reported separately by Tokei.
- **Session**: One persisted session artifact (a JSONL or `.jsonl.zst` rollout file, or a conversation database/JSON record). Root sessions and spawned child/subagent sessions (such as Claude Code `subagents/agent-*.jsonl` files or Codex forked/spawned rollouts) are scanned separately and deduplicated by session and event identity so replayed prefixes or mirrored copies are not double-counted.
- **Usage Event**: The usage attached to one persisted assistant message. It represents one provider response and is the unit Tokei adds to token and cost totals.
- **Attributed Child Usage**: Parent-session bookkeeping or rollup data that includes usage produced by a child/subagent session (such as Claude Code `cost-state` summaries that include subagent totals, or Codex forked/spawned rollout prefixes). When the child session's own usage events are available, Tokei subtracts or drops those already-logged child events so usage is counted once.
- **Project**: The working directory recorded by a session header. Usage from root and child sessions is assigned to that recorded directory.
- **Actual Cost**: Cost persisted with a usage event by the tool. Tokei uses the model price table only when actual cost is absent.
