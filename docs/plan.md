# Migrate `carl` from node to a pure Lua nvim plugin

## Goal
`carl` is an nvim plugin with no node process. It runs the `claude` CLI through `jobstart`, one read-only session per request, and keeps the workflow and floats that work today: plan, test, why, review, ask, explain, edit. The design is `../grey/docs/plan.md`, built here under the `carl` name. Every request still appends carl-schema events to `~/.config/carl/events.jsonl`, so cost history stays continuous.

## Where we are
- `carl serve` (`src/serve.ts`, `src/workflow.ts`) runs the workflow over JSON lines. It reuses `runSkill`, `ClaudeRunner`, the event log and the cost table.
- `lua/carl/ui.lua`, `lua/carl/rpc.lua`, `lua/carl/here.lua` and `plugin/carl.lua` draw the floats and talk to `carl serve`. Specs: `just test-lua`.
- `../grey` holds Lua ports of `models`, `options`, `recorder` and `session`, with specs. Its `core`, `prompt`, `vcs`, `events`, `cost` and `ui` files are empty.
- `~/.config/nvim/lua/carl.lua` is the older standalone version that shells out to `carl <skill> <file>`. It still works against the CLI.

## Decisions
- **This repo is the plugin.** Copy grey's four modules and specs into `lua/carl/` and `tests/`, renaming `grey` to `carl`. Grey's repo stops being the home of this work.
  - Commands are `:Carl*`, the transcript is `.agent/carl/transcript.md`, and the config dir is `~/.config/carl` (`CARL_CONFIG_DIR` overrides it). This keeps `events.jsonl` in one place.
- **Strangler order.** The floats and commands stay as they are. Each node responsibility moves into a Lua module that `ui` calls directly. `rpc.lua` and `carl serve` are deleted only after `ui` no longer calls them.
- **Behavior changes that come with the grey design.** Confirm these before step 1.
  - Sessions get `Read,Glob,Grep` only, with `--restricted`. Today they also get `Bash` under an OS sandbox. The model can no longer run git or shell commands, so the diff goes in the message.
  - `carl code` and its validation loop go away. `edit` replaces a range in your buffer and is the only writer.
  - `mentor`, `pr-review`, `feedback` are already gone from the working tree.
  - Diff source: `jj diff --git`, then `git diff HEAD` as today's `getGitDiff` does. Grey's plan says jj only. Recommendation: keep the git fallback, it is four lines.
- **Per-skill model and effort stay, as plugin options.** Grey's plan has only `:CarlModel` and `:CarlEffort` with one default. Carl's `plan` runs on opus with high effort, so `setup({ models = { plan = { model = "opus5.5", effort = "high" } } })` keeps that. `.carl/config.json` and `~/.config/carl/config.json` are not read. Confirm.
- **`stats`, `bench`, the metrics DB, `degradation` and `context-cost` do not move.** They read `events.jsonl` and need node. Tag the last node commit `node-final` and keep them there. Porting `stats` to Lua is a separate task. Until then, `events.jsonl` keeps its schema so that tag still reads new events.
- **Rules and skills carry over.** `rules/tools.md` names `Bash`, `Edit` and `Write`: rewrite it for three read tools. `git-policy.md`, `agents-file.md` and `help-error-messages.md` served `code` only: delete them, or keep a rule only if `edit` needs it. `skills/code.md` is deleted. `skills/review.md` and `skills/plan.md` change as in grey's steps 1.11 and 2.2.
- **The `claude` CLI is the only runtime dependency.** Flags are grey's list. The Bedrock env block comes from `src/claude-runner.ts`.

## Steps

### Milestone 0: freeze the baseline
0.1 Commit the working tree as it stands. Tag it `node-final`.
0.2 Record two real stream-json transcripts with the final node build: one `ask` that calls a tool, one failed run. Save them under `tests/fixtures/`. They are the parity input for the recorder and cost ports.
0.3 Capture the `prompt`, `skill` and `tool_call` events that `carl serve` wrote for the `ask` run. They are the parity target for `events`.

### Milestone 1: port the core, module by module
Each step keeps the plugin working: `ui` still calls `rpc` until step 1.9. Imports go one way: `models`, `options`, `recorder`, `session`, `prompt`, `vcs`, `events`, `cost`, `core`, `ui`.

1.1 **Bring in grey's `models`, `options`, `recorder`, `session` and their specs.** Rename the namespace. Make `options.build_env` match `BEDROCK_MODEL_IDS` and the env in `src/claude-runner.ts`. Check the argv against the live CLI with one `haiku5.5` request.
1.2 **`recorder`: parity with `RunRecorder`.** Replay the step 0.2 transcripts through both and compare usage, `first_turn`, turn prompt tokens, tool calls and the failure text. Port the remaining cases from `src/claude-runner.test.ts`.
1.3 **`cost`.** Port `MODEL_RATES`, `compute_cost` and the rate fingerprint from `src/skill.ts`, plus `format_status`. Spec: the same inputs give the same dollars as `skill.test.ts`.
1.4 **`events`.** `config_dir`, `write`, `new_id` (v4 UUID from `vim.uv.random`), ISO timestamps with milliseconds, `git_sha` and `git_branch`. Spec: field names and order equal the step 0.3 events byte for byte, apart from ids and times. The `test` event matches `recordTestRun`.
1.5 **`prompt`.** `build_persona(root, skill)`: rules, then the skill, then the workspace and `AGENTS.md`. `build_message({ test, diff, body })`: the `---` joined parts from `src/workflow.ts`. Spec: ported from `workflow.test.ts`.
1.6 **`vcs`.** `diff(root, cb)`, `cap(text, max, from)`, ANSI strip. Spec: ported from `workflow.test.ts`. The error outside a repo names the fix.
1.7 **`here`.** Add `location` and `parse_edit` beside the existing `apply_edit`. Spec: ported from `workflow.test.ts` and `serve.test.ts`.
1.8 **`core`.** `core.new(deps)` with `ask`, `plan`, `review`, `edit`, `explain`, `test`, `set_model`, `set_effort`, a serial queue, the transcript append, and the plan's rule that every request closes its own session. Spec: ported from `serve.test.ts` and grey's `core_spec` list.
1.9 **Switch `ui` from `rpc` to `core`.** The request and callback shapes already match. Delete `lua/carl/rpc.lua` and `tests/rpc_spec.lua`.
1.10 **Real-world check, with node still installed.**
  - Run the same `ask`, `plan`, `edit` and `explain` through the Lua path and the tagged node build. Compare `modelUsage`, cost and tool-call counts. A large gap means a flag or env difference.
  - Confirm `plan` with opus and high effort sends `--effort high`.
  - Quit nvim. `pgrep -fl 'claude -p'` shows nothing.

### Milestone 2: workflow content
2.2 Rewrite `rules/tools.md`. Delete the `code`-only rules and `skills/code.md`.
2.3 Check by hand: `gF` on a finding jumps to the line. `:CarlWhy` after a red `:CarlTest` sends the output and the diff. `:CarlEdit` refusal and stale-tick cases leave the buffer unchanged.

### Milestone 3: remove node
3.1 Delete `src/`, `dist/`, `node_modules/`, `package.json`, `package-lock.json`, `tsconfig*.json`, `jest.config.js`, `build.mjs`, `bench/`.
3.2 `devbox.json`: drop `nodejs` and `typescript-language-server`. `justfile`: keep `test-lua` (rename to `test`), add `format` and `lint` for Lua, drop the rest. `.gitignore`: drop node entries.
3.3 Rewrite `README.md`: install by runtimepath, `setup` options, commands, example maps, how the prompt float sends and discards, the three-tool sandbox, where events and the transcript go. Remove the node prerequisites, the shim and the Agent SDK sections.

### Milestone 4: your nvim config
4.1 Replace `~/.config/nvim/lua/carl.lua` with a plugin spec (`dir = "~/src-dheater/carl"`) and a keymap file that calls the `:Carl*` commands. Keep the same keys: `cp`, `ca`, `ce`, `cx`, `cc`, `ct`, `cw`, `cr`.
4.2 `<leader>cv` (code) has no target. Drop it, or point it at `:CarlEdit` with a range.
4.3 Keep `carl.lua.bak` until a week of use shows nothing is missing.

## Tests
All under `tests/`, run by `just test`. Every module except `ui` takes its I/O as arguments.
- `recorder_spec`: replays the saved transcripts and checks usage, tools and failures against numbers taken from the node build.
- `cost_spec`: equal dollars to `computeCost` for the same usage, including an unpriced model.
- `events_spec`: field order and names, UUID shape, timestamp format.
- `prompt_spec`, `vcs_spec`, `here_spec`: from the cases listed in steps 1.5 to 1.7.
- `session_spec`: a line split across three chunks, a second `init` line, a failed `result`, a job exit mid-turn.
- `core_spec`: one session per request and closed after it, `ask` sends no diff, `plan` writes before it closes, a call during a request runs after it, shared `run_id` and `invocation_id`, unknown model rejected.
- `ui` has no automated tests. Steps 1.10 and 2.3 cover it.

## Out of scope
- Porting `stats`, `bench` or the metrics DB. They stay at the `node-final` tag.
- A long-lived session, streaming reply text, interrupting a request, two requests at once.
- A config file. `setup` options only.
- Logging which review findings you keep.

## Risks
- **Losing `Bash`.** Questions that need `git log` or `git blame` get weaker answers. The fallback is to paste the output into the prompt. If it hurts, add `--add-dir` or a fixed list of read-only commands later, not a wide `Bash`.
- **The CLI's stream-json shape changes.** `claude` updates itself. The saved transcripts catch a break in `recorder`; pin a binary through an option if it happens.
- **Cost drift between the two implementations.** Step 1.10 compares them before node is deleted. After step 3.1 the tag is the only reference.
- **Stats go dark.** Until `stats` is ported, you read cost from the status line and by running the tagged build against `events.jsonl`.
- **Fast event context.** Buffer calls from `vim.system` callbacks need `vim.schedule`. `core` stays buffer-free so only `ui` has this risk.
- **Not read:** your lazy.nvim setup, `:help channel` beyond `jobstart`, `bench/` contents.

## Questions for you
- Is dropping `Bash` and `carl code` acceptable now, or should `code` survive until `edit` proves itself?
- Per-skill models as `setup` options, or the grey default of one model plus `:CarlModel`?
- Keep the git fallback for the diff?
