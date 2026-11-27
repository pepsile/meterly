# Domain Glossary

## Tool Usage

- **Tool**: An AI coding application whose locally persisted model activity is reported separately by Tokei.
- **Session**: One persisted session JSONL file. A
- **Usage Event**: The usage attached to one persisted assistant message. It represents one provider response and is the unit Tokei adds to token and cost totals.
- **Attributed Child Usage**: A
- **Project**: The working directory recorded by a session header. Usage from root and child sessions is assigned to that recorded directory.
- **Actual Cost**: Cost persisted with a usage event by the tool. Tokei uses the model price table only when actual cost is absent.
