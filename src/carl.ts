#!/usr/bin/env node

import {
  runSkill,
  runSkillWithValidation,
  resolveValidation,
  DEFAULT_MODELS,
  DEFAULT_MAX_RETRIES,
  getSkillModel,
  getSkillEffort,
  loadCarlConfig,
  type SkillValidation,
} from "./skill";
import { EFFORT_LEVELS, isEffortLevel } from "./types";
import type { EffortLevel } from "./types";
import { serve } from "./serve";
import { cmdStats } from "./stats-command";
import { ClaudeRunner, BEDROCK_MODEL_IDS } from "./claude-runner";
import type { AgentRunner } from "./types";
import { collectPrompt, openFileInEditor, getSkillOutputPath } from "./editor";
import { red } from "./colors";
import * as fs from "fs";
import * as path from "path";

/**
 * The runner for one run: a Claude Agent SDK query on Bedrock for the
 * configured model.
 */
function createRunner(skill: string, model: string): AgentRunner {
  const modelId = BEDROCK_MODEL_IDS[model];
  if (modelId) return new ClaudeRunner(modelId);

  throw new Error(
    `Model "${model}" is not a known Bedrock model.\n` +
      `Bedrock models: ${Object.keys(BEDROCK_MODEL_IDS).join(", ")}\n` +
      `Set a supported model for ${skill} in ~/.config/carl/config.json.`,
  );
}

function collectCommandPrompt(
  promptFile?: string,
  header?: string,
): string | null {
  let userInput: string | null;
  if (promptFile) {
    if (!fs.existsSync(promptFile)) {
      throw new Error(`Prompt file not found: ${promptFile}`);
    }
    userInput = fs.readFileSync(promptFile, "utf-8").trim() || null;
  } else {
    userInput = collectPrompt(header);
  }
  return userInput || null;
}

/**
 * `carl ask` and `carl plan`: one read-only session that answers in prose and
 * leaves the workspace alone. Neither validates — there is nothing to check when
 * nothing changed — so this is `carl code` without the loop.
 *
 * Returns whether a session ran, so `plan` can tell the human what to do with a
 * plan and stay quiet when there is none.
 */
async function cmdReadOnlyPrompt(
  workspaceRoot: string,
  skill: "ask" | "plan" | "edit",
  model: string,
  effort: EffortLevel,
  header: string,
  promptFile?: string,
): Promise<boolean> {
  const initialPrompt = collectCommandPrompt(promptFile, header);
  if (!initialPrompt) {
    console.log("No prompt provided. Cancelled.");
    return false;
  }

  await runSkill(
    workspaceRoot,
    skill,
    initialPrompt,
    model,
    effort,
    await createRunner(skill, model),
  );
  // An editor integration reads the reply from the notes file itself.
  const outputPath = getSkillOutputPath(workspaceRoot, skill);
  if (skill !== "edit" && fs.existsSync(outputPath)) {
    openFileInEditor(outputPath);
  }
  return true;
}

async function cmdPlan(
  workspaceRoot: string,
  model: string,
  effort: EffortLevel,
  promptFile?: string,
): Promise<void> {
  const ran = await cmdReadOnlyPrompt(
    workspaceRoot,
    "plan",
    model,
    effort,
    "# What should Carl plan?",
    promptFile,
  );
  if (!ran) return;
  // A plan is only worth writing if something acts on it, and the file is the
  // whole handoff: `carl code --plan` re-reads it, edits included.
  const planPath = path.relative(
    workspaceRoot,
    getSkillOutputPath(workspaceRoot, "plan"),
  );
  console.log(
    `Plan saved to ${planPath}. Edit it, then run \`carl code --plan\` to implement it.`,
  );
}

async function cmdReview(
  workspaceRoot: string,
  model: string,
  effort: EffortLevel,
): Promise<void> {
  const runner = await createRunner("review", model);
  await runSkill(
    workspaceRoot,
    "review",
    "Review all staged and uncommitted local changes. Make recommendations to the user.",
    model,
    effort,
    runner,
  );
  const outputPath = getSkillOutputPath(workspaceRoot, "review");
  if (fs.existsSync(outputPath)) openFileInEditor(outputPath);
}

/**
 * `carl code`: one session that changes the workspace, then the configured
 * check, then a repair loop.
 */
async function cmdValidatedPrompt(
  workspaceRoot: string,
  skill: "code",
  header: string,
  model: string,
  effort: EffortLevel,
  validation: SkillValidation | undefined,
  promptFile?: string,
): Promise<void> {
  const initialPrompt = collectCommandPrompt(promptFile, header);
  if (!initialPrompt) {
    console.log("No prompt provided. Cancelled.");
    return;
  }

  const result = await runSkillWithValidation(
    workspaceRoot,
    skill,
    initialPrompt,
    model,
    effort,
    await createRunner(skill, model),
    validation,
  );
  const outputPath = getSkillOutputPath(workspaceRoot, skill);
  if (fs.existsSync(outputPath)) openFileInEditor(outputPath);

  // Reported after the editor closes so it is the last thing on screen, and as a
  // non-zero exit so a keybind or script can tell a red run from a green one.
  // Not thrown: the notes are worth reading either way.
  const outcome = result.validation;
  if (outcome && !outcome.ok) {
    const runs = `${outcome.runs} run${outcome.runs === 1 ? "" : "s"}`;
    // What to do next depends on why carl stopped: more budget helps an exhausted
    // one and is useless on a stalled or timed-out one.
    const [what, next] = {
      budget: [
        `Validation is still failing after ${runs}`,
        `Fix it yourself, or run \`carl ${skill}\` again saying what to fix. Raise \`maxRetries\` in .carl/config.json to give carl more attempts.`,
      ],
      stalled: [
        `Validation is still failing after ${runs}, and the last session changed no files`,
        `Another run would repeat it, so carl stopped. Say what to fix and run \`carl ${skill}\` again.`,
      ],
      timeout: [
        `Validation did not finish, so nothing here is checked`,
        `Run the command yourself to see why, or point \`validate\` at a faster check.`,
      ],
      passed: [`Validation failed`, `Run the command yourself to see why.`],
    }[outcome.stopped];
    console.error(
      red(
        `${what}: \`${outcome.result.command}\`\n` +
          `Carl left the workspace as the last run made it — nothing was reverted.\n` +
          next,
      ),
    );
    if (outcome.result.output.trim()) {
      console.error(`\n${outcome.result.output.trim()}`);
    }
    process.exitCode = 1;
  }
}

/**
 * Notes from an earlier skill, used as this command's prompt: `carl code --plan`
 * takes the plan.
 *
 * The absence is checked here rather than left to the generic "prompt file not
 * found", because the fix is a different command and `carl reset` is a common way
 * to arrive here.
 */
function savedNotesPromptFile(
  command: string,
  flag: string,
  source: string,
  workspaceRoot: string,
): string {
  const notesPath = getSkillOutputPath(workspaceRoot, source);
  if (!fs.existsSync(notesPath)) {
    throw new Error(
      `\`carl ${command} ${flag}\` found nothing at ${path.relative(workspaceRoot, notesPath)}.\n` +
        `That file is written by \`carl ${source}\` and deleted by \`carl reset\`.\n` +
        `Run \`carl ${source}\` first, or pass a prompt file: carl ${command} <file>`,
    );
  }
  return notesPath;
}

function cmdReset(workspaceRoot: string): void {
  const agentDir = path.join(workspaceRoot, ".agent");
  if (fs.existsSync(agentDir)) {
    fs.rmSync(agentDir, { recursive: true, force: true });
    console.log("Cleared .agent/.");
  } else {
    console.log("Nothing to clear.");
  }
}

declare const CARL_VERSION: string;

function getVersion(): string {
  try {
    return CARL_VERSION;
  } catch {
    try {
      const pkgPath = path.join(__dirname, "..", "package.json");
      const pkg = JSON.parse(fs.readFileSync(pkgPath, "utf-8")) as {
        version: string;
      };
      return pkg.version;
    } catch {
      return "unknown";
    }
  }
}

function usage(): void {
  console.error("Usage: carl [--model <model>] [--effort <level>] <command>");
  console.error("");
  console.error("Options:");
  console.error("  --version              Print version and exit");
  console.error(
    "  --model <model>        Override the model for this run (ignores config and defaults)",
  );
  console.error(
    `                         Bedrock models: ${Object.keys(BEDROCK_MODEL_IDS).join(", ")}`,
  );
  console.error(
    "  --effort <level>       Override effort for this run: " +
      EFFORT_LEVELS.join(", ") +
      " (ignores config)",
  );
  console.error("");
  console.error("Commands:");
  console.error(
    `  code [<file>|--plan] Read prompt from file, from the saved plan (--plan), or open editor; run the implementation skill (default model: ${DEFAULT_MODELS.code})`,
  );
  console.error(
    `  ask [<file>]  Ask a question about the code; read-only session, answer written to .agent/notes/ask.md`,
  );
  console.error(
    `  edit [<file>] Write the lines an editor places at a location; read-only session, reply written as-is to .agent/notes/edit.md`,
  );
  console.error(
    `  plan [<file>] Plan a change without making it; read-only session, plan written to .agent/notes/plan.md for \`carl code --plan\``,
  );
  console.error(
    `  review        Run reviewer once (cleanup/refactor your own local changes)`,
  );
  console.error(
    "  serve         Run the editor workflow: JSON requests on stdin, replies on stdout (see nvim/)",
  );
  console.error("  reset         Clear .agent/");
  console.error(
    "  stats         Report cost, tokens, turns, and duration per skill from the event log",
  );
  console.error("");
  console.error("stats options:");
  console.error(
    "  --this-week | --this-month | --this-year | --all   Time range (default: --this-week)",
  );
  console.error(
    "  --from YYYY-MM-DD --to YYYY-MM-DD                  Explicit range (--to is inclusive)",
  );
  console.error("  --skill <name>         Limit the report to one skill");
  console.error("  --json                 Emit the aggregates as JSON");
  console.error(
    "  --rebuild              Discard the derived metrics cache and re-read the logs",
  );
  console.error("");
  console.error(
    "Config: ~/.config/carl/config.json (global default), .carl/config.json (local override, optional)",
  );
  console.error(
    `  { "models": ${JSON.stringify({ ...DEFAULT_MODELS, code: { model: DEFAULT_MODELS.code, effort: "medium" } }, null, 2)} }`,
  );
  console.error(
    `  A skill is a model string or { "model": ..., "effort": ... }; effort is one of ${EFFORT_LEVELS.join(", ")}. Omit it for the model's own default (adaptive thinking where available)`,
  );
  console.error("");
  console.error(
    `  "validate": "<shell command>"   After \`carl code\`, run this to check the work; on failure, re-run the skill with the output`,
  );
  console.error(
    `  "maxRetries": <n>               Repair runs allowed after a failed validation (default: ${DEFAULT_MAX_RETRIES}, 0 to report only)`,
  );
}

function resolveSkillArgs(
  skill: string,
  model: string | undefined,
  effort: EffortLevel | undefined,
  carlConfig: ReturnType<typeof loadCarlConfig>,
): { model: string; effort: EffortLevel } {
  return {
    model: model ?? getSkillModel(skill, carlConfig),
    effort: effort ?? getSkillEffort(skill, carlConfig),
  };
}

async function main(): Promise<void> {
  const rawArgs = process.argv.slice(2);

  if (rawArgs.includes("--version")) {
    console.log(`carl ${getVersion()}`);
    return;
  }

  let model: string | undefined;
  let effort: EffortLevel | undefined;
  const args: string[] = [];
  for (let i = 0; i < rawArgs.length; i++) {
    if (rawArgs[i] === "--model") {
      model = rawArgs[++i];
      if (!model) {
        console.error("error: --model requires a value");
        process.exit(1);
      }
    } else if (rawArgs[i] === "--effort") {
      const val = rawArgs[++i];
      if (!val) {
        console.error("error: --effort requires a value");
        process.exit(1);
      }
      if (!isEffortLevel(val)) {
        console.error(
          `error: --effort must be one of: ${EFFORT_LEVELS.join(", ")} (got: ${JSON.stringify(val)})`,
        );
        process.exit(1);
      }
      effort = val;
    } else {
      args.push(rawArgs[i]);
    }
  }

  const command = args[0];
  const workspaceRoot = process.cwd();

  try {
    // Reporting reads the event log only; it needs no config and must not
    // create one as a side effect of asking how much carl costs.
    if (command === "stats") {
      cmdStats(args.slice(1));
      return;
    }

    if (command === "serve") {
      await serve(workspaceRoot);
      return;
    }

    const carlConfig = loadCarlConfig(workspaceRoot);
    switch (command) {
      case "code": {
        if (args.length > 2) {
          console.error(
            "Usage: carl [--model <model>] [--effort <level>] code [<prompt-file> | --plan]",
          );
          process.exit(1);
        }
        const { model: resolvedModel, effort: resolvedEffort } =
          resolveSkillArgs("code", model, effort, carlConfig);
        await cmdValidatedPrompt(
          workspaceRoot,
          "code",
          "# What should Carl implement?",
          resolvedModel,
          resolvedEffort,
          resolveValidation(carlConfig),
          args[1] === "--plan"
            ? savedNotesPromptFile("code", "--plan", "plan", workspaceRoot)
            : args[1],
        );
        break;
      }
      case "ask":
      case "edit":
      case "plan": {
        if (args.length > 2) {
          console.error(
            `Usage: carl [--model <model>] [--effort <level>] ${command} [<prompt-file>]`,
          );
          process.exit(1);
        }
        const { model: resolvedModel, effort: resolvedEffort } =
          resolveSkillArgs(command, model, effort, carlConfig);
        if (command === "plan") {
          await cmdPlan(workspaceRoot, resolvedModel, resolvedEffort, args[1]);
        } else {
          await cmdReadOnlyPrompt(
            workspaceRoot,
            command,
            resolvedModel,
            resolvedEffort,
            command === "edit"
              ? "# What should Carl write?"
              : "# What do you want to ask Carl?",
            args[1],
          );
        }
        break;
      }
      case "review": {
        const { model: resolvedModel, effort: resolvedEffort } =
          resolveSkillArgs("review", model, effort, carlConfig);
        await cmdReview(workspaceRoot, resolvedModel, resolvedEffort);
        break;
      }
      case "reset":
        cmdReset(workspaceRoot);
        break;
      default:
        usage();
        process.exit(1);
    }
  } catch (error: any) {
    console.error(red(error.message ?? String(error)));
    process.exit(1);
  }
}

export const cliPromise = main().catch((error) => {
  console.error(error);
  process.exit(1);
});
