import test from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const Core = require("./challenge_core.js");

const TYPES = new Set(["pickHealthy", "identifySignal", "spotTactic"]);

test("题库结构合法：4 选项、答案下标有效、有解释、id 唯一", () => {
  assert.ok(Core.BANK.length >= 12, "题库至少 12 题");
  const ids = new Set();
  for (const q of Core.BANK) {
    assert.ok(!ids.has(q.id), `重复 id ${q.id}`);
    ids.add(q.id);
    assert.ok(TYPES.has(q.type), `${q.id} 未知题型 ${q.type}`);
    assert.equal(q.options.length, 4, `${q.id} 选项数`);
    assert.equal(new Set(q.options).size, 4, `${q.id} 选项重复`);
    assert.ok(q.answer >= 0 && q.answer < 4, `${q.id} answer 越界`);
    assert.ok(q.explain && q.explain.length >= 8, `${q.id} 缺解释`);
    assert.ok(q.prompt && q.ask && q.tag, `${q.id} 缺字段`);
  }
});

test("三类题型与三类风险标签都有覆盖", () => {
  const types = new Set(Core.BANK.map((q) => q.type));
  assert.deepEqual([...types].sort(), [...TYPES].sort());
  const tags = Core.BANK.map((q) => q.tag).join("|");
  assert.ok(tags.includes("打压"), "缺打压/否定");
  assert.ok(tags.includes("绕过拒绝"), "缺绕过拒绝");
  assert.ok(tags.includes("露骨内容请求"), "缺露骨内容请求");
});

test("抽题不重复，且选项顺序被重排后正确答案仍指向原正确文本", () => {
  const rng = Core.mulberry32(42);
  const s = Core.newSession({ rng });
  assert.equal(s.questions.length, Core.ROUND_SIZE);
  const ids = new Set(s.questions.map((q) => q.id));
  assert.equal(ids.size, Core.ROUND_SIZE, "一局内不应抽到重复题");
  for (const q of s.questions) {
    const origin = Core.BANK.find((b) => b.id === q.id);
    assert.equal(q.options[q.answer], origin.options[origin.answer], `${q.id} 答案错位`);
    assert.equal(q.options.length, 4);
  }
});

test("答对计分：基础 100 + 连击 20×min(连击,5)，连击封顶后单题 200", () => {
  const s = Core.newSession({ rng: Core.mulberry32(7) });
  const gains = [];
  for (let i = 0; i < 10; i++) {
    const q = Core.currentQuestion(s);
    const r = Core.answer(s, q.answer);
    assert.equal(r.correct, true);
    gains.push(r.gained);
    if (i < 9) Core.next(s);
  }
  assert.deepEqual(gains, [120, 140, 160, 180, 200, 200, 200, 200, 200, 200]);
  assert.equal(s.score, 1800);
  assert.equal(s.bestCombo, 10);
  assert.equal(s.finished, true);
  assert.equal(s.correctCount, 10);
  assert.equal(Core.grade(s.correctCount, s.questions.length).letter, "S");
});

test("答错得 0 分、连击清零、记录错题，且一题不能重复作答", () => {
  const s = Core.newSession({ rng: Core.mulberry32(11) });
  const q = Core.currentQuestion(s);
  const wrongIndex = (q.answer + 1) % 4;
  const r = Core.answer(s, wrongIndex);
  assert.equal(r.correct, false);
  assert.equal(r.gained, 0);
  assert.equal(r.correctIndex, q.answer);
  assert.equal(s.combo, 0);
  assert.equal(s.score, 0);
  assert.equal(s.wrong.length, 1);
  assert.equal(s.wrong[0].answer, q.answer);
  assert.equal(Core.answer(s, q.answer), null, "同一题不应允许二次作答");
  Core.next(s);
  assert.equal(s.selected, null);
  const q2 = Core.currentQuestion(s);
  const r2 = Core.answer(s, q2.answer);
  assert.equal(r2.gained, 120, "连击清零后首题答对回到 120");
});

test("10 题答完即结束，next 不再前进，评级按正确率分档", () => {
  const s = Core.newSession({ rng: Core.mulberry32(3) });
  for (let i = 0; i < 10; i++) {
    const q = Core.currentQuestion(s);
    Core.answer(s, i % 2 === 0 ? q.answer : (q.answer + 1) % 4);
    if (!s.finished) Core.next(s);
  }
  assert.equal(s.finished, true);
  assert.equal(s.correctCount, 5);
  assert.equal(s.wrong.length, 5);
  assert.equal(Core.currentQuestion(s), null);
  assert.equal(Core.grade(5, 10).letter, "C");
  assert.equal(Core.grade(8, 10).letter, "A");
  assert.equal(Core.grade(9, 10).letter, "S");
  assert.equal(Core.grade(7, 10).letter, "B");
});

test("同一种子可复现同一局题目顺序", () => {
  const a = Core.newSession({ rng: Core.mulberry32(2026) });
  const b = Core.newSession({ rng: Core.mulberry32(2026) });
  assert.deepEqual(a.questions.map((q) => q.id), b.questions.map((q) => q.id));
  assert.deepEqual(a.questions.map((q) => q.options), b.questions.map((q) => q.options));
});

test("正确项不会总在同一位置（选项确实被打乱）", () => {
  const positions = new Set();
  for (let seed = 1; seed <= 30; seed++) {
    const s = Core.newSession({ rng: Core.mulberry32(seed) });
    for (const q of s.questions) positions.add(q.answer);
  }
  assert.ok(positions.size >= 3, `正确项位置分布过窄：${[...positions]}`);
});
