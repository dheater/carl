/**
 * `carl serve`: the pairing workflow for an editor. One JSON object per line on
 * stdin and stdout.
 *
 *   -> {"id":1,"method":"ask","params":{"text":"..."}}
 *   <- {"event":"progress","id":1,"line":"..."}
 *   <- {"id":1,"result":{...}}   or   {"id":1,"error":"..."}
 *
 * Every request starts a fresh read-only session and ends with its reply. The
 * server runs one request at a time, in arrival order, and holds only the
 * model, the effort and the last test run. The editor holds everything the
 * human sees.
 */
import { spawn } from "child_process";
import * as fs from "fs";
import * as path from "path";
import { BEDROCK_MODEL_IDS, ClaudeRunner } from "./claude-runner";
import { getGitDiff } from "./git";
import {
  buildUsageSummary,
  getSkillEffort,
  getSkillModel,
  loadCarlConfig,
  recordTestRun,
  runSkill,
  type RunSkillResult,
} from "./skill";
import { EFFORT_LEVELS, isEffortLevel, type EffortLevel } from "./types";
import {
  buildMessage,
  describeTest,
  location,
  parseEdit,
  stripAnsi,
  TEST_OUTPUT_CAP,
  type Range,
  type TestRun,
} from "./workflow";

export type Deps = {
  workspaceRoot: string;
  /** A fresh read-only session for one request. */
  runSkill: (
    skill: string,
    prompt: string,
    model: string,
    effort: EffortLevel,
    onProgress: (line: string) => void,
  ) => Promise<RunSkillResult>;
  runTest: (recipe: string) => Promise<TestRun & { durationMs: number }>;
  diff: () => string | null;
  defaults: (skill: string) => { model: string; effort: EffortLevel };
  appendTranscript: (markdown: string) => void;
};

type Params = Record<string, any>;

export type Server = {
  handle(
    method: string,
    params: Params,
    progress: (line: string) => void,
  ): Promise<unknown>;
};

export function createServer(deps: Deps): Server {
  let model: string | undefined;
  let effort: EffortLevel | undefined;
  let lastTest: TestRun | undefined;

  function settingsFor(skill: string) {
    const d = deps.defaults(skill);
    return { model: model ?? d.model, effort: effort ?? d.effort };
  }

  async function ask(
    skill: string,
    body: string,
    parts: { test?: TestRun; diff?: boolean },
    progress: (line: string) => void,
    heading: string,
  ) {
    const { model: m, effort: e } = settingsFor(skill);
    const prompt = buildMessage({
      test: parts.test,
      diff: parts.diff ? deps.diff() : undefined,
      body,
    });
    deps.appendTranscript(`## ${heading}\n\n${body}\n`);
    const result = await deps.runSkill(skill, prompt, m, e, progress);
    const status = buildUsageSummary(result.usage, result.durationMs);
    deps.appendTranscript(
      `## carl (${skill}, ${m})\n\n${result.response}\n\n_${status}_\n`,
    );
    return { text: result.response, status, model: m, effort: e };
  }

  async function atLocation(
    skill: "edit" | "explain",
    params: Params,
    progress: (line: string) => void,
  ) {
    const range = params.range as Range;
    const text = String(params.text ?? "").trim();
    if (skill === "edit" && !text) throw new Error("edit needs an instruction");
    const body = location(
      String(params.path),
      range,
      params.lines as string[],
      text,
    );
    const out = await ask(skill, body, {}, progress, `You (${skill})`);
    return skill === "edit" ? { ...out, edit: parseEdit(out.text) } : out;
  }

  return {
    async handle(method, params, progress) {
      switch (method) {
        case "ask": {
          const test = params.useTest ? lastTest : undefined;
          if (params.useTest && !test) throw new Error("no test has run yet");
          return ask(
            "ask",
            String(params.text ?? ""),
            { test, diff: Boolean(test) },
            progress,
            test ? `Test run (${describeTest(test)})` : "You",
          );
        }
        case "plan":
          return ask(
            "plan",
            String(params.text ?? ""),
            { diff: true },
            progress,
            "You",
          );
        case "review":
          return ask(
            "review",
            "Review the working-copy diff above. Make recommendations to the user.",
            { test: lastTest, diff: true },
            progress,
            "You (review)",
          );
        case "explain":
        case "edit":
          return atLocation(method, params, progress);
        case "test": {
          const recipe = String(params.recipe || "test");
          const run = await deps.runTest(recipe);
          lastTest = { recipe, exitCode: run.exitCode, output: run.output };
          const { model: m, effort: e } = settingsFor("ask");
          recordTestRun(
            deps.workspaceRoot,
            recipe,
            run.durationMs,
            { exit_code: run.exitCode, output_chars: run.output.length },
            m,
            e,
          );
          return { ...lastTest, durationMs: run.durationMs };
        }
        case "last_test":
          return lastTest ?? null;
        case "set_model": {
          const alias = String(params.alias);
          if (!BEDROCK_MODEL_IDS[alias]) {
            throw new Error(
              `Model "${alias}" is not a known Bedrock model.\nBedrock models: ${Object.keys(BEDROCK_MODEL_IDS).join(", ")}`,
            );
          }
          model = alias;
          return { model, effort: effort ?? "default" };
        }
        case "set_effort": {
          if (!isEffortLevel(params.level)) {
            throw new Error(
              `effort must be one of: ${EFFORT_LEVELS.join(", ")}`,
            );
          }
          effort = params.level;
          return { model: model ?? settingsFor("ask").model, effort };
        }
        default:
          throw new Error(`unknown method "${method}"`);
      }
    },
  };
}

function runJust(
  workspaceRoot: string,
  recipe: string,
): Promise<TestRun & { durationMs: number }> {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    const child = spawn("just", [recipe], {
      cwd: workspaceRoot,
      env: { ...process.env, NO_COLOR: "1", FORCE_COLOR: "0" },
    });
    let output = "";
    child.stdout.on("data", (d) => (output += d));
    child.stderr.on("data", (d) => (output += d));
    child.on("error", (err) =>
      reject(new Error(`could not run \`just ${recipe}\`: ${err.message}`)),
    );
    child.on("close", (code) => {
      const clean = stripAnsi(output);
      resolve({
        recipe,
        exitCode: code,
        // Cap here too so the editor never receives a megabyte of log.
        output:
          clean.length > TEST_OUTPUT_CAP
            ? clean.slice(-TEST_OUTPUT_CAP)
            : clean,
        durationMs: Date.now() - started,
      });
    });
  });
}

export function realDeps(workspaceRoot: string): Deps {
  const config = loadCarlConfig(workspaceRoot);
  const transcript = path.join(
    workspaceRoot,
    ".agent",
    "carl",
    "transcript.md",
  );
  return {
    workspaceRoot,
    runSkill: (skill, prompt, m, e, onProgress) =>
      runSkill(
        workspaceRoot,
        skill,
        prompt,
        m,
        e,
        new ClaudeRunner(BEDROCK_MODEL_IDS[m]),
        {
          onProgress,
        },
      ),
    runTest: (recipe) => runJust(workspaceRoot, recipe),
    diff: () => getGitDiff(workspaceRoot),
    defaults: (skill) => ({
      model: getSkillModel(skill, config),
      effort: getSkillEffort(skill, config),
    }),
    appendTranscript: (markdown) => {
      fs.mkdirSync(path.dirname(transcript), { recursive: true });
      fs.appendFileSync(transcript, `${markdown}\n`);
    },
  };
}

/** Reads requests from stdin until it closes. */
export async function serve(workspaceRoot: string): Promise<void> {
  // The protocol owns stdout; runSkill logs timing lines with console.log.
  const write = process.stdout.write.bind(process.stdout);
  console.log = (...args) => console.error(...args);
  const send = (message: object) => write(`${JSON.stringify(message)}\n`);

  const server = createServer(realDeps(workspaceRoot));
  let queue: Promise<unknown> = Promise.resolve();

  const dispatch = (line: string) => {
    let request: { id: number; method: string; params?: Params };
    try {
      request = JSON.parse(line);
    } catch {
      send({ error: `invalid JSON: ${line.slice(0, 80)}` });
      return;
    }
    queue = queue.then(async () => {
      try {
        const result = await server.handle(
          request.method,
          request.params ?? {},
          (progress) =>
            send({ event: "progress", id: request.id, line: progress }),
        );
        send({ id: request.id, result });
      } catch (err: any) {
        send({ id: request.id, error: err?.message ?? String(err) });
      }
    });
  };

  let buffer = "";
  process.stdin.setEncoding("utf-8");
  process.stdin.on("data", (chunk: string) => {
    buffer += chunk;
    let nl: number;
    while ((nl = buffer.indexOf("\n")) >= 0) {
      const line = buffer.slice(0, nl).trim();
      buffer = buffer.slice(nl + 1);
      if (line) dispatch(line);
    }
  });
  await new Promise<void>((resolve) => process.stdin.on("end", resolve));
  await queue;
}
