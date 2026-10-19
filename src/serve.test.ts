import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import { createServer, type Deps } from "./serve";

// `test` appends to the event log; keep it out of the real one.
beforeAll(() => {
  process.env.CARL_CONFIG_DIR = fs.mkdtempSync(
    path.join(os.tmpdir(), "carl-serve-test-"),
  );
});

function setup(reply = "the reply") {
  const calls: { skill: string; prompt: string; model: string }[] = [];
  const transcript: string[] = [];
  const deps: Deps = {
    workspaceRoot: "/nonexistent-carl-test",
    runSkill: async (skill, prompt, model) => {
      calls.push({ skill, prompt, model });
      return { response: reply, runId: "r", mutations: 0, durationMs: 1000 };
    },
    runTest: async (recipe) => ({
      recipe,
      exitCode: 1,
      output: "boom",
      durationMs: 5,
    }),
    diff: () => "the diff",
    defaults: () => ({ model: "sonnet5.5", effort: "default" }),
    appendTranscript: (m) => transcript.push(m),
  };
  return { server: createServer(deps), calls, transcript };
}

const noop = () => {};

describe("serve", () => {
  it("ask sends no diff", async () => {
    const { server, calls } = setup();
    await server.handle("ask", { text: "how?" }, noop);
    expect(calls[0].prompt).toBe("# Message\n\nhow?");
  });

  it("plan sends the diff", async () => {
    const { server, calls } = setup();
    await server.handle("plan", { text: "goal" }, noop);
    expect(calls[0].skill).toBe("plan");
    expect(calls[0].prompt).toContain("the diff");
  });

  it("ask with useTest needs a test, then sends its output and the diff", async () => {
    const { server, calls } = setup();
    await expect(
      server.handle("ask", { text: "why", useTest: true }, noop),
    ).rejects.toThrow("no test has run yet");
    await server.handle("test", { recipe: "test" }, noop);
    await server.handle("ask", { text: "why", useTest: true }, noop);
    expect(calls[0].prompt).toContain("fail (exit 1)");
    expect(calls[0].prompt).toContain("boom");
    expect(calls[0].prompt).toContain("the diff");
  });

  it("explain sends the location", async () => {
    const { server, calls } = setup();
    await server.handle(
      "explain",
      { path: "a.ts", range: { first: 1, last: 1 }, lines: ["x"], text: "" },
      noop,
    );
    expect(calls[0].skill).toBe("explain");
    expect(calls[0].prompt).toContain("Location: a.ts:1-1");
  });

  it("set_model rejects unknown aliases and applies known ones", async () => {
    const { server, calls } = setup();
    await expect(
      server.handle("set_model", { alias: "gpt" }, noop),
    ).rejects.toThrow('Model "gpt" is not a known Bedrock model');
    await server.handle("set_model", { alias: "opus5.5" }, noop);
    await server.handle("ask", { text: "q" }, noop);
    expect(calls[0].model).toBe("opus5.5");
  });

  it("records each turn in the transcript", async () => {
    const { server, transcript } = setup();
    await server.handle("ask", { text: "q" }, noop);
    expect(transcript[0]).toContain("## You");
    expect(transcript[1]).toContain("## carl (ask, sonnet5.5)");
  });
});
