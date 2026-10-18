import * as fs from "fs";
import * as os from "os";
import * as path from "path";

jest.mock("child_process", () => ({
  spawnSync: jest.fn(),
}));

jest.mock("./git", () => ({
  getHeadSha: jest.fn().mockReturnValue("abc1234"),
  getGitStatus: jest.fn().mockReturnValue({
    isRepo: true,
    trackedChanged: [],
    untracked: [],
  }),
}));

jest.mock("./skill", () => {
  const actual = jest.requireActual("./skill") as typeof import("./skill");
  return {
    ...actual,
    runSkill: jest.fn(),
    runSkillWithValidation: jest.fn(),
  };
});

jest.mock("./editor", () => {
  const actual = jest.requireActual("./editor") as typeof import("./editor");
  return {
    ...actual,
    collectPrompt: jest.fn(),
    openFileInEditor: jest.fn(),
  };
});

describe("carl CLI", () => {
  const originalArgv = process.argv;
  let promptDir: string;
  let promptFile: string;
  let configDir: string;

  beforeEach(() => {
    jest.resetModules();
    jest.clearAllMocks();
    const childProcess =
      require("child_process") as typeof import("child_process");
    (
      childProcess.spawnSync as jest.MockedFunction<
        typeof childProcess.spawnSync
      >
    ).mockReturnValue({ status: 0, signal: null } as any);
    const editor = require("./editor") as typeof import("./editor");
    (
      editor.collectPrompt as jest.MockedFunction<typeof editor.collectPrompt>
    ).mockReturnValue("ship it");
    const skill = require("./skill") as typeof import("./skill");
    (skill.runSkill as jest.MockedFunction<any>).mockResolvedValue({
      response: "done",
      runId: "run-1",
    });
    (
      skill.runSkillWithValidation as jest.MockedFunction<any>
    ).mockResolvedValue({ response: "done", runId: "run-1" });
    promptDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-prompt-"));
    promptFile = path.join(promptDir, "prompt.md");
    fs.writeFileSync(promptFile, "ship it\n", "utf-8");
    configDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-cli-config-"));
    process.env.CARL_CONFIG_DIR = configDir;
    fs.writeFileSync(
      path.join(configDir, "config.json"),
      JSON.stringify({ models: { code: "sonnet5.5" } }),
      "utf-8",
    );
  });

  afterEach(() => {
    process.argv = originalArgv;
    jest.restoreAllMocks();
    delete process.env.CARL_CONFIG_DIR;
    if (fs.existsSync(promptDir)) {
      fs.rmSync(promptDir, { recursive: true, force: true });
    }
    if (fs.existsSync(configDir)) {
      fs.rmSync(configDir, { recursive: true, force: true });
    }
  });

  async function runLoadedCli(): Promise<void> {
    const carl = require("./carl") as typeof import("./carl");
    await carl.cliPromise;
  }

  async function expectCliSuccess(args: string[], cwd: string): Promise<void> {
    process.argv = ["node", "carl", ...args];
    const cwdSpy = jest.spyOn(process, "cwd").mockReturnValue(cwd);
    const exitSpy = jest
      .spyOn(process, "exit")
      .mockImplementation((() => undefined) as never);
    const errorSpy = jest.spyOn(console, "error").mockImplementation(() => {});
    const logSpy = jest.spyOn(console, "log").mockImplementation(() => {});

    try {
      await runLoadedCli();
      expect(exitSpy).not.toHaveBeenCalled();
      expect(errorSpy).not.toHaveBeenCalled();
    } finally {
      cwdSpy.mockRestore();
      exitSpy.mockRestore();
      errorSpy.mockRestore();
      logSpy.mockRestore();
    }
  }

  describe("code", () => {
    test("runs the code skill with prompt from file", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-code-cli-"));
      const skill = require("./skill") as typeof import("./skill");
      fs.writeFileSync(
        path.join(configDir, "config.json"),
        JSON.stringify({}),
        "utf-8",
      );

      try {
        await expectCliSuccess(["code", promptFile], tmpDir);
        expect(skill.runSkillWithValidation).toHaveBeenCalledWith(
          tmpDir,
          "code",
          "ship it",
          skill.DEFAULT_MODELS.code,
          "default",
          expect.any(Object),
          undefined,
        );
      } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });

    test("cancels without running code when the editor prompt is blank", async () => {
      const tmpDir = fs.mkdtempSync(
        path.join(os.tmpdir(), "carl-code-cancel-"),
      );
      const editor = require("./editor") as typeof import("./editor");
      const skill = require("./skill") as typeof import("./skill");
      (
        editor.collectPrompt as jest.MockedFunction<typeof editor.collectPrompt>
      ).mockReturnValueOnce(null);

      try {
        await expectCliSuccess(["code"], tmpDir);
        expect(skill.runSkillWithValidation).not.toHaveBeenCalled();
      } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });

    test("exits non-zero and prints the failure when validation never passes", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-code-fail-"));
      const skill = require("./skill") as typeof import("./skill");
      (
        skill.runSkillWithValidation as jest.MockedFunction<any>
      ).mockResolvedValue({
        response: "done",
        runId: "run-1",
        validation: {
          ok: false,
          runs: 2,
          stopped: "budget",
          result: {
            command: "npm test",
            ok: false,
            exitCode: 1,
            timedOut: false,
            output: "1 test failed: expected 2, got 3",
            durationMs: 1200,
          },
        },
      });

      process.argv = ["node", "carl", "code", promptFile];
      const cwdSpy = jest.spyOn(process, "cwd").mockReturnValue(tmpDir);
      const errorSpy = jest
        .spyOn(console, "error")
        .mockImplementation(() => {});
      const logSpy = jest.spyOn(console, "log").mockImplementation(() => {});
      const originalExitCode = process.exitCode;

      try {
        await runLoadedCli();
        expect(process.exitCode).toBe(1);
        const printed = errorSpy.mock.calls.map((c) => String(c[0])).join("\n");
        expect(printed).toContain("Validation is still failing after 2 runs");
        expect(printed).toContain("npm test");
        // The human never saw the suite's own output, so carl has to show it.
        expect(printed).toContain("expected 2, got 3");
      } finally {
        process.exitCode = originalExitCode;
        cwdSpy.mockRestore();
        errorSpy.mockRestore();
        logSpy.mockRestore();
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });

    test("says raising maxRetries will not help a stalled run", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-code-stall-"));
      const skill = require("./skill") as typeof import("./skill");
      (
        skill.runSkillWithValidation as jest.MockedFunction<any>
      ).mockResolvedValue({
        response: "done",
        runId: "run-1",
        validation: {
          ok: false,
          runs: 2,
          stopped: "stalled",
          result: {
            command: "npm test",
            ok: false,
            exitCode: 1,
            timedOut: false,
            output: "1 test failed",
            durationMs: 1200,
          },
        },
      });

      process.argv = ["node", "carl", "code", promptFile];
      const cwdSpy = jest.spyOn(process, "cwd").mockReturnValue(tmpDir);
      const errorSpy = jest
        .spyOn(console, "error")
        .mockImplementation(() => {});
      const logSpy = jest.spyOn(console, "log").mockImplementation(() => {});
      const originalExitCode = process.exitCode;

      try {
        await runLoadedCli();
        expect(process.exitCode).toBe(1);
        const printed = errorSpy.mock.calls.map((c) => String(c[0])).join("\n");
        expect(printed).toContain("the last session changed no files");
        // Offering more budget here would be advice that cannot work.
        expect(printed).not.toContain("maxRetries");
      } finally {
        process.exitCode = originalExitCode;
        cwdSpy.mockRestore();
        errorSpy.mockRestore();
        logSpy.mockRestore();
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });
  });

  describe("ask", () => {
    test("runs the ask skill and never validates", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-ask-cli-"));
      const skill = require("./skill") as typeof import("./skill");
      fs.writeFileSync(
        path.join(configDir, "config.json"),
        JSON.stringify({ validate: "npm test" }),
        "utf-8",
      );

      try {
        await expectCliSuccess(["ask", promptFile], tmpDir);
        expect(skill.runSkill).toHaveBeenCalledWith(
          tmpDir,
          "ask",
          "ship it",
          skill.DEFAULT_MODELS.ask,
          "default",
          expect.any(Object),
        );
        // A configured `validate` is about changed files, and ask changes none.
        expect(skill.runSkillWithValidation).not.toHaveBeenCalled();
      } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });

    test("cancels without a session when the editor prompt is blank", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-ask-cancel-"));
      const editor = require("./editor") as typeof import("./editor");
      const skill = require("./skill") as typeof import("./skill");
      (
        editor.collectPrompt as jest.MockedFunction<typeof editor.collectPrompt>
      ).mockReturnValueOnce(null);

      try {
        await expectCliSuccess(["ask"], tmpDir);
        expect(skill.runSkill).not.toHaveBeenCalled();
      } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });
  });

  describe("edit", () => {
    test("runs the edit skill without validating or opening the reply", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-edit-cli-"));
      const skill = require("./skill") as typeof import("./skill");
      const editor = require("./editor") as typeof import("./editor");
      fs.writeFileSync(
        path.join(configDir, "config.json"),
        JSON.stringify({ validate: "npm test" }),
        "utf-8",
      );

      try {
        await expectCliSuccess(["edit", promptFile], tmpDir);
        expect(skill.runSkill).toHaveBeenCalledWith(
          tmpDir,
          "edit",
          "ship it",
          skill.DEFAULT_MODELS.edit,
          "default",
          expect.any(Object),
        );
        expect(skill.runSkillWithValidation).not.toHaveBeenCalled();
        expect(editor.openFileInEditor).not.toHaveBeenCalled();
      } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });
  });

  describe("plan", () => {
    test("runs the plan skill and says how to implement the plan", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-plan-cli-"));
      const skill = require("./skill") as typeof import("./skill");
      const logSpy = jest.spyOn(console, "log").mockImplementation(() => {});

      try {
        process.argv = ["node", "carl", "plan", promptFile];
        const cwdSpy = jest.spyOn(process, "cwd").mockReturnValue(tmpDir);
        try {
          await runLoadedCli();
        } finally {
          cwdSpy.mockRestore();
        }

        expect(skill.runSkill).toHaveBeenCalledWith(
          tmpDir,
          "plan",
          "ship it",
          skill.DEFAULT_MODELS.plan,
          "default",
          expect.any(Object),
        );
        // The plan is worthless if the human does not know what consumes it.
        const printed = logSpy.mock.calls.map((c) => String(c[0])).join("\n");
        expect(printed).toContain(".agent/notes/plan.md");
        expect(printed).toContain("carl code --plan");
      } finally {
        logSpy.mockRestore();
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });

    test("says nothing about implementing when the prompt was blank", async () => {
      const tmpDir = fs.mkdtempSync(
        path.join(os.tmpdir(), "carl-plan-cancel-"),
      );
      const editor = require("./editor") as typeof import("./editor");
      const skill = require("./skill") as typeof import("./skill");
      (
        editor.collectPrompt as jest.MockedFunction<typeof editor.collectPrompt>
      ).mockReturnValueOnce(null);
      const logSpy = jest.spyOn(console, "log").mockImplementation(() => {});

      try {
        process.argv = ["node", "carl", "plan"];
        const cwdSpy = jest.spyOn(process, "cwd").mockReturnValue(tmpDir);
        try {
          await runLoadedCli();
        } finally {
          cwdSpy.mockRestore();
        }

        expect(skill.runSkill).not.toHaveBeenCalled();
        const printed = logSpy.mock.calls.map((c) => String(c[0])).join("\n");
        expect(printed).not.toContain("carl code --plan");
      } finally {
        logSpy.mockRestore();
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });
  });

  describe("code --plan", () => {
    test("implements the saved plan, verbatim, as the prompt", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-fromplan-"));
      const skill = require("./skill") as typeof import("./skill");
      const planPath = path.join(tmpDir, ".agent/notes/plan.md");
      fs.mkdirSync(path.dirname(planPath), { recursive: true });
      // Including the human's edits: the file is the handoff, not the response
      // the plan session happened to return.
      fs.writeFileSync(planPath, "# Plan\n\nStep 1: do it.\n", "utf-8");
      fs.writeFileSync(
        path.join(configDir, "config.json"),
        JSON.stringify({}),
        "utf-8",
      );

      try {
        await expectCliSuccess(["code", "--plan"], tmpDir);
        expect(skill.runSkillWithValidation).toHaveBeenCalledWith(
          tmpDir,
          "code",
          "# Plan\n\nStep 1: do it.",
          skill.DEFAULT_MODELS.code,
          "default",
          expect.any(Object),
          undefined,
        );
      } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });

    test("names the command that writes a plan when there is none", async () => {
      const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "carl-noplan-"));
      const skill = require("./skill") as typeof import("./skill");
      process.argv = ["node", "carl", "code", "--plan"];
      const cwdSpy = jest.spyOn(process, "cwd").mockReturnValue(tmpDir);
      const exitSpy = jest
        .spyOn(process, "exit")
        .mockImplementation((() => undefined) as never);
      const errorSpy = jest
        .spyOn(console, "error")
        .mockImplementation(() => {});

      try {
        await runLoadedCli();
        expect(skill.runSkillWithValidation).not.toHaveBeenCalled();
        expect(exitSpy).toHaveBeenCalledWith(1);
        const printed = errorSpy.mock.calls.map((c) => String(c[0])).join("\n");
        expect(printed).toContain(".agent/notes/plan.md");
        expect(printed).toContain("carl plan");
      } finally {
        cwdSpy.mockRestore();
        exitSpy.mockRestore();
        errorSpy.mockRestore();
        fs.rmSync(tmpDir, { recursive: true, force: true });
      }
    });
  });
});
