/**
 * The pairing workflow's pure parts: the message each request sends, the caps on
 * what goes into it, and the reply an editor places in a buffer. `serve.ts`
 * does the I/O; nothing here touches a file, a process or a buffer.
 */

export const DIFF_CAP = 40_000;
export const TEST_OUTPUT_CAP = 8_000;

export type TestRun = {
  recipe: string;
  exitCode: number | null;
  output: string;
};

/** A selection, or a cursor line that new lines go below. */
export type Range = { first: number; last: number } | { line: number };

/** Keeps the start or the end of `text`, and says what it cut. */
export function cap(text: string, max: number, keep: "start" | "end"): string {
  if (text.length <= max) return text;
  const cut = text.length - max;
  return keep === "start"
    ? `${text.slice(0, max)}\n[carl cut the last ${cut} characters]`
    : `[carl cut the first ${cut} characters]\n${text.slice(cut)}`;
}

const ANSI = /\u001b\[[0-9;?]*[ -/]*[@-~]/g;

export function stripAnsi(text: string): string {
  return text.replace(ANSI, "");
}

/** What a test run looks like in a message and in the transcript. */
export function describeTest(test: TestRun): string {
  return `just ${test.recipe}: ${test.exitCode === 0 ? "pass" : `fail (exit ${test.exitCode})`}`;
}

/**
 * Joins the parts that exist with `---`. The message is last because it is the
 * request; the rest is evidence for it.
 */
export function buildMessage(parts: {
  test?: TestRun;
  diff?: string | null;
  body?: string;
}): string {
  const sections: string[] = [];
  if (parts.test) {
    sections.push(
      `# Test run\n\n${describeTest(parts.test)}\n\n${cap(parts.test.output, TEST_OUTPUT_CAP, "end")}`,
    );
  }
  if (parts.diff) {
    sections.push(
      `# Working-copy diff\n\n${cap(parts.diff, DIFF_CAP, "start")}`,
    );
  }
  if (parts.body) sections.push(`# Message\n\n${parts.body}`);
  return sections.join("\n\n---\n\n");
}

/** The `Location:` block `skills/edit.md` and `skills/explain.md` expect. */
export function location(
  path: string,
  range: Range,
  lines: string[],
  instruction: string,
): string {
  const head =
    "first" in range
      ? `Location: ${path}:${range.first}-${range.last}`
      : `Location: ${path}:${range.line} (insert after this line)`;
  const body = `${head}\n\n\`\`\`\n${lines.join("\n")}\n\`\`\``;
  return instruction ? `${body}\n\n${instruction}` : body;
}

export type EditReply =
  | { kind: "lines"; lines: string[] }
  | { kind: "refuse"; reason: string };

/**
 * The reply is the lines as written: one trailing newline dropped, no code fence
 * stripped. A fenced reply goes into the buffer as it came, and `u` undoes it.
 */
export function parseEdit(reply: string): EditReply {
  if (!reply.trim()) throw new Error("edit reply was empty");
  const refusal = reply.match(/^REFUSE:([\s\S]*)$/);
  if (refusal) return { kind: "refuse", reason: refusal[1].trim() };
  return { kind: "lines", lines: reply.replace(/\n$/, "").split("\n") };
}
