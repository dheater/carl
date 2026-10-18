import {
  buildMessage,
  cap,
  location,
  parseEdit,
  stripAnsi,
  DIFF_CAP,
} from "./workflow";

describe("cap", () => {
  it("keeps the start and names the cut", () => {
    expect(cap("abcdef", 4, "start")).toBe(
      "abcd\n[carl cut the last 2 characters]",
    );
  });
  it("keeps the end and names the cut", () => {
    expect(cap("abcdef", 4, "end")).toBe(
      "[carl cut the first 2 characters]\ncdef",
    );
  });
  it("leaves short text alone", () => {
    expect(cap("abc", 4, "start")).toBe("abc");
  });
});

describe("stripAnsi", () => {
  it("removes colour escapes", () => {
    expect(stripAnsi("\u001b[31mred\u001b[0m")).toBe("red");
  });
});

describe("buildMessage", () => {
  it("skips missing parts and puts the message last", () => {
    const out = buildMessage({
      test: { recipe: "test", exitCode: 1, output: "boom" },
      diff: "d",
      body: "why?",
    });
    expect(out.indexOf("# Test run")).toBeLessThan(
      out.indexOf("# Working-copy diff"),
    );
    expect(out.endsWith("# Message\n\nwhy?")).toBe(true);
    expect(out).toContain("just test: fail (exit 1)");
    expect(buildMessage({ body: "hi" })).toBe("# Message\n\nhi");
  });
  it("caps the diff", () => {
    const out = buildMessage({ diff: "x".repeat(DIFF_CAP + 5) });
    expect(out).toContain("[carl cut the last 5 characters]");
  });
});

describe("location", () => {
  it("names a selection", () => {
    expect(location("a.ts", { first: 2, last: 3 }, ["x", "y"], "rename")).toBe(
      "Location: a.ts:2-3\n\n```\nx\ny\n```\n\nrename",
    );
  });
  it("names a cursor as an insertion", () => {
    expect(location("a.ts", { line: 4 }, ["x"], "")).toBe(
      "Location: a.ts:4 (insert after this line)\n\n```\nx\n```",
    );
  });
});

describe("parseEdit", () => {
  it("keeps lines as written, dropping one trailing newline", () => {
    expect(parseEdit("a\n\nb\n")).toEqual({
      kind: "lines",
      lines: ["a", "", "b"],
    });
    expect(parseEdit("```\na\n```")).toEqual({
      kind: "lines",
      lines: ["```", "a", "```"],
    });
  });
  it("turns REFUSE into a reason", () => {
    expect(parseEdit("REFUSE: needs an import\n")).toEqual({
      kind: "refuse",
      reason: "needs an import",
    });
  });
  it("rejects an empty reply", () => {
    expect(() => parseEdit("  \n")).toThrow("edit reply was empty");
  });
});
