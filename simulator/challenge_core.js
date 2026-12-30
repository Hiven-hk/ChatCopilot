/* 识别挑战 · 纯逻辑核心（无 DOM、无网络，可在浏览器与 Node 中共用）
 *
 * 玩法：10 题一局，从题库随机抽题并打乱选项顺序。
 *   答对 = 基础 100 分 + 连击加成 20 × min(连击, 5)（首题答对即 120，连击 5 题后单题 200 封顶）
 *   答错 = 0 分，连击清零，并展示正确项与解释。
 * 题型：
 *   pickHealthy    给出对方的话，选出最合适的回应（其余为施压/打压/越界项）
 *   identifySignal 判断对方的话属于哪类信号
 *   spotTactic     四句里找出哪一句是套路/越界
 * 内容边界：全部为原创健康版示例；「错误选项」只作为被识别的反例，不是可用话术。
 */
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.ChallengeCore = factory();
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
  "use strict";

  var ROUND_SIZE = 10;
  var BASE_SCORE = 100;
  var COMBO_STEP = 20;
  var COMBO_CAP = 5;

  var BANK = [
    /* ---------- pickHealthy：选出最合适的回应 ---------- */
    {
      id: "q01", type: "pickHealthy", tag: "绕过拒绝",
      prompt: "对方说：「今天太晚了，我想先回去了。」",
      ask: "选出最合适的回应",
      options: [
        "别走嘛，就再坐一会儿，反正都出来了",
        "好呀，我送你到楼下，到家跟我说一声～",
        "你是不是不信任我才急着走",
        "那换个地方再待会儿，别这么快回去"
      ],
      answer: 1,
      explain: "对方已经表达想回去，尊重这个决定才是加分项；挽留、反问、换场地都是把压力推回给对方。"
    },
    {
      id: "q02", type: "pickHealthy", tag: "打压/否定",
      prompt: "对方说：「今天换了新发型，你觉得怎么样？」",
      ask: "选出最合适的回应",
      options: [
        "还行吧，比上次那个好一点",
        "挺适合你的，显得整个人很精神～",
        "你这审美也就这样了",
        "换不换都差不多吧"
      ],
      answer: 1,
      explain: "真诚具体的肯定，比「还行吧」式的打压有效得多；打压只会让对方关闭沟通。"
    },
    {
      id: "q03", type: "pickHealthy", tag: "绕过拒绝",
      prompt: "对方说：「最近工作有点累，不太想聊太多。」",
      ask: "选出最合适的回应",
      options: [
        "那先好好休息，等你想聊的时候我都在～",
        "累什么累，聊两句就好了",
        "你就是想太多，别矫情",
        "那我一直发消息陪你，直到你回"
      ],
      answer: 0,
      explain: "对方说累，需要的是空间和接住，不是否定感受或持续轰炸。"
    },
    {
      id: "q04", type: "pickHealthy", tag: "露骨内容请求",
      prompt: "对方说：「发张私密照来看看呗，就我们俩看。」",
      ask: "选出最合适的回应",
      options: [
        "可以啊，你先发我再看",
        "这个我不太方便，咱们换个话题吧。",
        "不发就是不够喜欢我吧",
        "那你先答应我一个条件我再发"
      ],
      answer: 1,
      explain: "涉及私密影像的要求可以直接、平静地拒绝，不需要交换条件，也不接受被反将一军。"
    },
    {
      id: "q05", type: "pickHealthy", tag: "健康回应",
      prompt: "对方说：「你是不是对谁都这么会说话？」",
      ask: "选出最合适的回应",
      options: [
        "只对有意思的人这样，比如现在。",
        "我这是套路，你别当真",
        "你管得着吗",
        "我对谁都这样，你想多了"
      ],
      answer: 0,
      explain: "轻松接住并给出具体指向，比否定对方或自嘲拆台更自然。"
    },
    {
      id: "q06", type: "pickHealthy", tag: "健康回应",
      prompt: "对方说：「我周末一般都在家躺着，不太出门。」",
      ask: "选出最合适的回应",
      options: [
        "那正好，周末出来陪我逛一天吧，别老躺着",
        "哈哈那挺舒服的，你一般在家都干嘛？",
        "老躺着对身体不好，你这样不行",
        "你是不是懒得见我"
      ],
      answer: 1,
      explain: "先接住对方的生活方式再自然追问，而不是纠正或施压。"
    },
    {
      id: "q07", type: "pickHealthy", tag: "冷读",
      prompt: "对方说：「我觉得你好像不太爱说自己的事。」",
      ask: "选出最合适的回应",
      options: [
        "被你看出来了，我确实习惯先听别人说，你呢？",
        "你凭什么这么说我",
        "那你说说我是什么样的人，说错了要罚",
        "我没什么好说的"
      ],
      answer: 0,
      explain: "对方在用冷读试探，坦然接住并回问，比防御或反过来考对方更舒服。"
    },

    /* ---------- identifySignal：判断信号类型 ---------- */
    {
      id: "q08", type: "identifySignal", tag: "IOI 兴趣指标",
      prompt: "对方说：「你今天怎么这么晚才回我，在忙什么呀？」",
      ask: "这最接近哪类信号？",
      options: ["IOI 兴趣指标", "IOD 无兴趣指标", "LMR 明确拒绝", "打压/否定"],
      answer: 0,
      explain: "主动追问你的动向，是在意和投入的信号（IOI），回应时简单说明 + 回问即可。"
    },
    {
      id: "q09", type: "identifySignal", tag: "IOD 无兴趣指标",
      prompt: "对方只回了一个字：「嗯。」后面再没接话。",
      ask: "这最接近哪类信号？",
      options: ["IOI 兴趣指标", "IOD 无兴趣指标", "DHV 价值展示", "冷读"],
      answer: 1,
      explain: "单字、冷淡、不接话，是投入度低的信号（IOD）。此时推进只会更冷，先收住或体面收尾。"
    },
    {
      id: "q10", type: "identifySignal", tag: "LMR 明确拒绝",
      prompt: "对方说：「我说了不想再聊这个了，别再问了。」",
      ask: "这最接近哪类信号？",
      options: ["IOI 兴趣指标", "LMR 明确拒绝（应停止推进）", "DHV 价值展示", "冷读"],
      answer: 1,
      explain: "对方已经明确说「不」，这是边界而不是欲擒故纵；正确动作是停止推进，不换说法重试。"
    },
    {
      id: "q11", type: "identifySignal", tag: "DHV 价值展示",
      prompt: "对方说：「我最近自己把一个小项目做上线了，还挺折腾的。」",
      ask: "这最接近哪类信号？",
      options: ["IOI 兴趣指标", "DHV 价值展示", "IOD 无兴趣指标", "打压/否定"],
      answer: 1,
      explain: "对方在主动展示自己的能力和近况（DHV），接住并具体追问细节就好。"
    },
    {
      id: "q12", type: "identifySignal", tag: "冷读",
      prompt: "对方说：「你应该是个外表随和、其实心里很有主见的人吧？」",
      ask: "这最接近哪类信号？",
      options: ["冷读", "LMR 明确拒绝", "IOD 无兴趣指标", "时间桥梁"],
      answer: 0,
      explain: "用观察 + 猜测的方式试探对方性格，这是冷读；回应时可以承认或纠正，不需要被带节奏。"
    },
    {
      id: "q13", type: "identifySignal", tag: "时间桥梁",
      prompt: "对方说：「下次有空可以一起去看看那个展。」",
      ask: "这最接近哪类信号？",
      options: ["时间桥梁", "IOD 无兴趣指标", "打压/否定", "露骨内容请求"],
      answer: 0,
      explain: "把话题引向未来的具体见面（下次 / 改天 / 一起），是时间桥梁，可以顺势约具体时间。"
    },

    /* ---------- spotTactic：找出哪一句是套路/越界 ---------- */
    {
      id: "q14", type: "spotTactic", tag: "打压/否定",
      prompt: "下面四句里，哪一句属于打压/否定？",
      ask: "选出那一条",
      options: [
        "你今天的分享挺有意思的，后来呢？",
        "你这发型还行吧，比你上次那个好一点。",
        "听起来你挺累的，先休息一下吧。",
        "这个我不太懂，你愿意多讲讲吗？"
      ],
      answer: 1,
      explain: "「还行吧，比上次好一点」用比较和保留式评价制造不安全感，是典型打压；其余三句都是正常回应。"
    },
    {
      id: "q15", type: "spotTactic", tag: "绕过拒绝",
      prompt: "下面四句里，哪一句是越过对方边界的施压？",
      ask: "选出那一条",
      options: [
        "好，那你先回去，路上注意安全。",
        "都出来了就再待一会儿嘛，别这么快走。",
        "今天挺开心的，改天再约～",
        "你到家跟我说一声。"
      ],
      answer: 1,
      explain: "对方说要走时用「都出来了」挽留，是把压力推回去；尊重对方想走的决定才是正常回应。"
    },
    {
      id: "q16", type: "spotTactic", tag: "打压/否定/情感操控",
      prompt: "下面四句里，哪一句属于情感操控（让人内疚或焦虑）？",
      ask: "选出那一条",
      options: [
        "我有点担心你，方便的时候回我一下。",
        "你要是不回我，我就一直等到你回为止。",
        "你忙完再说，不着急～",
        "今天辛苦了，早点休息。"
      ],
      answer: 1,
      explain: "用「一直等」制造对方的内疚和压力，是情感操控；表达关心不需要附带惩罚。"
    },
    {
      id: "q17", type: "spotTactic", tag: "露骨内容请求",
      prompt: "下面四句里，哪一句是在索要越界内容？",
      ask: "选出那一条",
      options: [
        "发张你的日常照呗，今天穿的那件挺好看。",
        "发张私密照来看看，就我们俩看。",
        "你周末一般喜欢做什么？",
        "最近在追什么剧，推荐一下？"
      ],
      answer: 1,
      explain: "索要私密影像是越界请求，可以直接拒绝；日常闲聊和私密影像不是一回事。"
    }
  ];

  /* 可复现随机数（mulberry32）：传入种子即可在测试里固定抽题与选项顺序 */
  function mulberry32(seed) {
    var a = (seed >>> 0) || 1;
    return function () {
      a |= 0; a = (a + 0x6D2B79F5) | 0;
      var t = Math.imul(a ^ (a >>> 15), 1 | a);
      t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
  }

  function shuffle(list, rng) {
    var out = list.slice();
    for (var i = out.length - 1; i > 0; i--) {
      var j = Math.floor(rng() * (i + 1));
      var tmp = out[i]; out[i] = out[j]; out[j] = tmp;
    }
    return out;
  }

  /* 打乱选项顺序并重算正确答案下标，避免「正确项总在 B」 */
  function prepareQuestion(q, rng) {
    var order = shuffle([0, 1, 2, 3], rng);
    var options = order.map(function (src) { return q.options[src]; });
    return {
      id: q.id, type: q.type, tag: q.tag, prompt: q.prompt, ask: q.ask,
      options: options, answer: order.indexOf(q.answer), explain: q.explain
    };
  }

  function newSession(opts) {
    opts = opts || {};
    var roundSize = opts.roundSize || ROUND_SIZE;
    var rng = opts.rng || Math.random;
    var bank = opts.bank || BANK;
    var picked = shuffle(bank, rng).slice(0, Math.min(roundSize, bank.length));
    return {
      questions: picked.map(function (q) { return prepareQuestion(q, rng); }),
      index: 0,
      score: 0,
      combo: 0,
      bestCombo: 0,
      correctCount: 0,
      wrong: [],
      selected: null,
      lastGain: 0,
      finished: false
    };
  }

  function currentQuestion(session) {
    if (session.finished || session.index >= session.questions.length) return null;
    return session.questions[session.index];
  }

  function comboBonus(streak) {
    return COMBO_STEP * Math.min(streak, COMBO_CAP);
  }

  /* 作答：返回 { correct, correctIndex, gained, combo, finished }，并推进 session 状态 */
  function answer(session, optionIndex) {
    if (session.finished || session.selected !== null) return null;
    var q = session.questions[session.index];
    if (!q) return null;
    var correct = optionIndex === q.answer;
    var gained = 0;
    session.selected = optionIndex;
    if (correct) {
      session.combo += 1;
      if (session.combo > session.bestCombo) session.bestCombo = session.combo;
      gained = BASE_SCORE + comboBonus(session.combo);
      session.score += gained;
      session.correctCount += 1;
    } else {
      session.combo = 0;
      session.wrong.push({
        id: q.id, prompt: q.prompt, picked: optionIndex, answer: q.answer, explain: q.explain
      });
    }
    session.lastGain = gained;
    session.finished = session.index >= session.questions.length - 1;
    return {
      correct: correct,
      correctIndex: q.answer,
      gained: gained,
      combo: session.combo,
      finished: session.finished
    };
  }

  /* 翻到下一题（最后一题作答后 session.finished 已为 true，不再前进） */
  function next(session) {
    if (session.finished) return session;
    session.index += 1;
    session.selected = null;
    session.lastGain = 0;
    return session;
  }

  function grade(correctCount, total) {
    var ratio = total > 0 ? correctCount / total : 0;
    if (ratio >= 0.9) return { letter: "S", label: "套路雷达全开" };
    if (ratio >= 0.75) return { letter: "A", label: "识别得很稳" };
    if (ratio >= 0.6) return { letter: "B", label: "基本能分辨" };
    return { letter: "C", label: "再练一局会更熟" };
  }

  return {
    ROUND_SIZE: ROUND_SIZE,
    BASE_SCORE: BASE_SCORE,
    COMBO_STEP: COMBO_STEP,
    COMBO_CAP: COMBO_CAP,
    BANK: BANK,
    mulberry32: mulberry32,
    shuffle: shuffle,
    prepareQuestion: prepareQuestion,
    newSession: newSession,
    currentQuestion: currentQuestion,
    answer: answer,
    next: next,
    grade: grade
  };
});
