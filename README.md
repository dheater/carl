# Carl

Opinionated AI development workflow CLI: ask about the code, plan a change,
write it, review your own changes.

## Why

I have tried spec-driven development with sopisticated AI orchastration. I
prefer being the orcharstrator and using AI as an assistance tool. I've found
that being to far from the implementation means I can't effectively answer
questions about, debug, and maintain the code. Carl is my effort to find a good
balance between human and AI coding. Carl's commands are intentionally
single-shot. I find this helps me keep iterations small and keeps me in the
loop.

I prefer my text editor over small prompt boxes. That is why Carl uses $EDITOR
as a "Tom Riddle's Diary" interface. When Carl is run, you enter your prompt in
your editor. When Carl responds, its output is also written into your editor.
This allows you to edit the output, save it, and feed the file back as the next
prompt. This works very well for iterating between `carl review` and
`carl code`.

Off a terminal — backgrounded, piped, or in CI — Carl opens no editor. It prints
the path it wrote instead, and a command with no prompt file exits with the file
to pass.

## Prerequisites

- Node.js 18+. Carl is developed and tested on Node 26.
- macOS or Linux. Every run needs an OS sandbox and fails without one: macOS
  ships Seatbelt, and Linux needs `bubblewrap` installed. Windows is
  unsupported.
- AWS credentials with Bedrock access, in the environment or a profile the AWS
  SDK chain can find (`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`, `~/.aws`,
  or an IAM role).
- `just` — optional; it only saves you writing the shim by hand.

## Install

Carl installs from source and runs out of its clone:

```bash
git clone https://github.com/dheater/carl.git
cd carl
npm ci          # installs dependencies and builds dist/carl.mjs via `prepare`
just install    # writes the shim to ~/.local/bin/carl
carl --version
```

If you would rather not install `just`, the shim is one line:

```bash
echo "exec node \"$(pwd)/dist/carl.mjs\" \"\$@\"" > ~/.local/bin/carl
chmod +x ~/.local/bin/carl
```

Either way, `~/.local/bin` needs to be on your `PATH`.

The shim points back at the clone on purpose. `dist/carl.mjs` is not
self-contained: the agent runtime is the Claude Agent SDK, which runs a Claude
Code binary out of `node_modules/`, so the bundle needs it present. Copying
`carl.mjs` somewhere on its own will not work, and there is no single-file
release for the same reason.

To update: `git pull && npm ci`. Re-run `just install` only if you moved the
clone.

### Do I have to install Claude Code first?

No. The Claude Agent SDK is an npm dependency and ships its own Claude Code
binary for your platform, so `npm ci` installs everything. An existing Claude
Code installation neither helps nor interferes: carl loads none of your
`~/.claude` settings, hooks, skills, or CLAUDE.md files, and saves no session
transcripts there.

`npm ci` prints an `allow-scripts` warning listing packages whose install
scripts were skipped. That is expected and nothing is broken: the SDK's binaries
are prebuilt.

## Neovim

`carl serve` speaks JSON lines on stdin and stdout, and the repo root is also an
nvim plugin that drives it with two floats: a prompt and a response. Add the
clone to the runtimepath (lazy.nvim: `dir = "~/src-dheater/carl"`) with `carl`
on your `PATH`, or set `vim.g.carl_cmd = { "node", "/path/dist/carl.mjs", "serve" }`.

| Command | Does |
| --- | --- |
| `:CarlPlan` | Plan in the prompt float; the reply opens in the response float and is saved to `.agent/notes/plan.md`. |
| `:CarlTest [recipe]` | Runs `just <recipe>` (default `test`). A failure opens its output; a pass only notifies. |
| `:CarlWhy` | Opens an ask prompt about the last test run. The output and the diff go out when you send. |
| `:CarlReview` | Reviews the working-copy diff. |
| `:CarlAsk` | Asks a question. |
| `:CarlExplain [question]` | Explains the cursor line or the visual selection. |
| `:CarlEdit {instruction}` | Replaces the selection, or inserts below the cursor line. `u` undoes it. |
| `:CarlToggle` | Hides whichever float is showing, or shows the draft, or the last reply. |
| `:CarlModel`, `:CarlEffort`, `:CarlStop` | Session settings; stop the server. |

`:w` or `:wq` in the prompt sends it; `:q` discards the draft; `:CarlToggle`
hides it and keeps it. `:CarlEdit` is the only command that changes your code,
and it discards a reply if the buffer changed while it ran. Replies are appended
to `.agent/carl/transcript.md`. Specs: `just test-lua`.

## Configuration

On first run, carl writes `~/.config/carl/config.json`:

```json
{
  "models": {
    "code": "sonnet5.5",
    "ask": "sonnet5.5",
    "plan": "opus5.5",
    "review": "sonnet5.5"
  }
}
```

A per-project `.carl/config.json` is optional and overrides the global file
field-by-field. `CARL_CONFIG_DIR` overrides the global directory (used by
tests).

Edit `~/.config/carl/config.json` to change the models and effort levels. Each
skill is a model string, which uses the model's default effort, or an object
that adds an effort:

```json
{
  "models": {
    "code": { "model": "sonnet5.5", "effort": "medium" },
    "ask": "sonnet5.5"
  }
}
```

Effort is one of `low`, `medium`, `high`, `xhigh`, `max`, or `default`, the
strings on the model cards. A model rejects levels it lacks. Without an effort,
the model decides: adaptive thinking where the model has it. The top-level
`effort` and `efforts` keys no longer exist; carl refuses a config that has
them. The log and `carl stats` record the effort each run used (`default` when
unset).

There is nothing to configure for AWS beyond having credentials. Every model is
invoked through a us-east-1 inference profile; AWS refuses on-demand invocation
of these models any other way, so there is no region to configure.

Earlier versions had a `"backend"` field. It is gone, and an existing
config.json that still names it keeps working — the key is ignored.

### Validation

```json
{
  "validate": "just check",
  "maxRetries": 2
}
```

`validate` is the shell command that decides whether a change is good. After
`carl code` stops, carl runs it in the workspace root through
a shell (so `just lint && just test` works), and if it fails, starts a **fresh**
session with the original request, the previous session's summary, and the
command's output — up to `maxRetries` repair runs (default `2`; `0` validates
and reports without repairing). Whether the tests pass is a fact about the
workspace, so carl checks it instead of asking the model whether it is done.

`maxRetries` is a ceiling, not a promise to spend: **a repair session that
changed no file ends the loop.** It cannot have changed the outcome, so another
run would only re-roll the same dice at full price. That is why the budget needs
no upper bound — the gate, not the number, is what stops a runaway.

Because it is a per-project fact, `validate` usually belongs in the project's
own `.carl/config.json`. With no `validate` configured, carl runs the skill once
and hands back. It tells the session not to run tests or builds, and to end its
summary with the commands that would check its work.

Details worth knowing:

- `carl code` validates — it is the one command that changes the
  workspace. `ask`, `plan` and `review` are read-only, so there is nothing
  to check.
- The model is told which command carl will run, and told not to run it or any
  other test or build. Carl runs the check after the session stops.
- A second or later repair session is told how many repairs already failed, so
  it reconsiders instead of retrying the previous session's fix.
- The last 8000 characters of combined stdout and stderr go to the repair
  session. Runners print failures last, so the tail is the useful end.
- A command that has not finished in 15 minutes is killed and **not** retried:
  `spawnSync` discards a killed process's output, so there would be nothing to
  hand the repair session.
- "Changed no file" means no successful `write`/`edit` tool call. `bash` does
  not count — nearly every session runs it to look around — so a session that
  only mutated files through `sed -i` reads as stalled. The cost of that is
  stopping early and handing back to you.
- If validation is still failing when the loop ends, carl says so after the
  notes close, prints the output, and exits non-zero. Nothing is reverted — the
  workspace is left as the last run made it. The message says _why_ it stopped,
  because raising `maxRetries` helps an exhausted budget and helps nothing else.

Each validated run appends a `validation` event to `~/.config/carl/events.jsonl`
recording how the loop ended, so the defaults can be argued from data rather
than taste:

```bash
jq -r 'select(.event=="validation") | [.meta.repairs, .meta.passed, .meta.stopped] | @tsv' \
  ~/.config/carl/events.jsonl | sort | uniq -c
```

Read the columns as: how many repairs it took, whether it ended green, and what
ended it (`passed`, `budget`, `stalled`, `timeout`). A pile of `1  true  passed`
says one repair earns its keep; `stalled` rows are runs the gate saved you from
paying for. The per-attempt `validate` events carry `session_mutations` if you
want to see it attempt by attempt. `carl stats` does not report any of this yet.

## Runtime

The agent itself is the
[Claude Agent SDK](https://github.com/anthropics/claude-agent-sdk-typescript),
pointed at Bedrock. Carl runs one query per skill run and reads its message
stream for the output, token accounting, and tool timings.

Three consequences worth knowing:

- **The persona is the whole system prompt.** Carl's rules and skill replace
  Claude Code's own prompt, so nothing sits ahead of the rules'
  `[ABSOLUTE — overrides all]` block. The model gets `Read`, `Grep`, `Glob` and
  `Bash`, plus `Edit` and `Write` where the skill may change the workspace —
  nothing else Claude Code ships. The log records them lowercased (`read`,
  `edit`), as earlier runtimes spelled them, so `carl stats` keeps grouping old
  and new runs together.
- **`ask`, `plan` and `review` are sandboxed read-only** — they cannot write at
  all. `code` runs workspace-write. Read-only skills get no write tools, and `bash` runs
  in the OS sandbox (Seatbelt on macOS, bubblewrap on Linux) with the workspace
  denied for writing, so it cannot route around them. A machine with no sandbox
  fails the run rather than running it unenforced. The sandbox also limits
  network access from `bash`.
- **No session is saved.** Each run starts from an empty conversation and
  nothing is written to `~/.claude/projects/`. The human carries state from one
  run to the next.

## Usage

```
carl [--model <model>] <command>
carl --version
```

| Command                      | What it does                                                                                |
| ---------------------------- | ------------------------------------------------------------------------------------------- |
| `carl code [<prompt-file>]`  | Open editor (or read file) for a prompt; run the implementation skill; open notes in editor |
| `carl code --plan`           | Implement the plan in `.agent/notes/plan.md`, your edits included                           |
| `carl ask [<prompt-file>]`   | Ask a question about the code; read-only, answer opens in editor                            |
| `carl plan [<prompt-file>]`  | Plan a change without making it; read-only, plan opens in editor                            |
| `carl review`                | Review staged/uncommitted local changes; open notes in editor                               |
| `carl reset`                 | Clear `.agent/`                                                                             |
| `carl stats`                 | Report cost, tokens, turns, and duration per skill                                          |

`--model <model>` overrides the model for that run. Bedrock aliases: `haiku5.5`,
`sonnet5.5`, `opus5.5`.

`--effort <level>` overrides how much the model thinks for that run, using the
levels above.

While a skill runs, carl streams progress to **stderr** — one timestamped line
per model request, per tool call the agent's program makes, and per thing the
agent says on its way to the answer:

```
  [3s] thinking…
  [7s] read {"file_path":"src/skill.ts"}
  [9s] grep {"pattern":"runSkill"}
```

It is stderr so that redirecting stdout keeps the progress on your terminal, and
piping stdout keeps the progress out of the pipe. `carl code 2>/dev/null`
silences it; `carl code 2>progress.log` follows it from another window.

Diagnostics are appended to `~/.config/carl/events.jsonl`, one JSON object per
line.

## Ask and plan

Two read-only commands for the part of the work that is thinking rather than
typing. Neither can change a file — the sandbox is read-only, so "writes
nothing" is enforced rather than promised.

```bash
carl ask                     # editor opens for the question
carl ask question.md         # or read it from a file
carl plan                    # editor opens; the plan lands in .agent/notes/plan.md
carl code --plan             # implement that plan, your edits included
```

`carl ask` answers a question about the code and writes the answer to
`.agent/notes/ask.md`. It is one turn, not a chat session: to follow up, edit
the answer file and pass it back with `carl ask .agent/notes/ask.md`. That is
the same diary loop `review` and `code` use, and it keeps you in the loop by
construction. The skill is told to lead with the answer, cite `path:line`, and
say "I don't know" rather than guess.

`carl plan` investigates and writes an implementation plan — goal, files to
touch, ordered steps, tests, out of scope, risks — to `.agent/notes/plan.md`. It
opens in your editor when the session ends, which is where the plan is approved:
**edit the file until it says what you want built, then run
`carl code --plan`.** That reads the file back verbatim, your edits included, as
the implementation prompt. The plan session and the implementation session share
no memory, so anything you delete from the plan is gone and anything you add is
instruction.

`carl code --plan` fails with a pointer to `carl plan` when there is no plan
file. `carl reset` deletes it along with the rest of `.agent/`.

Both commands respect `models` in config.json under the keys `ask` and `plan`.
Consider a high effort for `plan`: it is the cheap step whose mistakes are paid
for by the expensive one after it.

### Why not Claude Code's plan mode

Claude Code has a plan permission mode, and carl deliberately does not use it.
Its exit asks a human to approve the plan mid-run, and carl has no interactive
channel during a run: carl's approval is the editor, after the run. So
`carl plan` is a carl skill with a read-only sandbox and a file handoff, which
lands in the same place: explore, do not touch the code, present a plan a human
approves before anything is built.

## Stats

`carl stats` reports what carl costs and how hard it is working, broken out by
skill.

```
carl stats                                  # this week (default)
carl stats --this-month
carl stats --this-year
carl stats --all
carl stats --from 2026-08-01 --to 2026-08-05 # --to is inclusive
carl stats --skill code
carl stats --json                            # aggregates for downstream charting
```

```
SKILL      RUNS    COST  $/RUN  p50 DUR  p50 TURNS  p50 TOKENS  p50 TOOLS  CACHE  ERR
code        246  $78.95  $0.34      57s         10        127k         12    94%   6%
review       33   $5.58  $0.17      47s        8.5        127k         14    89%   3%
TOTAL       287  $84.53  $0.32      56s         10        127k                     6%
```

Also printed: per-skill cost/duration/turn/token histograms, per-tool call
counts and error rates, and breakdowns by effort level, workspace, and day.

The event log is the source of truth. `~/.config/carl/metrics.db` is a derived
cache that is refreshed incrementally on every run; delete it or pass
`--rebuild` at any time and it is reconstructed from the log.

Unpriced runs (no token data recorded, or a model with no known rates) are
reported as unpriced, never as $0.

**Costs are always reported at current rates, including historical runs.** These
metrics exist to show whether a change to carl made it cheaper, so every run is
priced with one rate table; pricing each run at the rates in effect on its own
date would make a vendor price change look like a regression in carl. When the
rate table changes, the next `carl stats` reprices every cached run and says so.
Historical invoices will not match — use AWS Cost Explorer for billing.

## Vim integration

TODO

## License

MIT
