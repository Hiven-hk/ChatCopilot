"""候选评分/清洗口径回归（借鉴 jev-chat/jev-chat-jarvis-ios 无需真机的 Shared 口径回归）。

运行：python -m unittest discover -s server/tests -t . -v
注意：权重与阈值为 03 §3 先验，需 600–1000 条标注离线校准；本测试只验证口径一致性。
"""
from __future__ import annotations

import os
import sys
import unittest

SERVER_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, SERVER_DIR)

from models import ToneProfile  # noqa: E402
from ranking import rank_candidates, score_candidate  # noqa: E402

TONE = ToneProfile()


class RankingContractTests(unittest.TestCase):
    def test_score_formula_and_hard_gate(self):
        text = "周末有空的话一起找个安静的咖啡店坐坐，时间你定，不方便也完全没关系～"
        target = "这周末有空一起喝咖啡吗？"
        s = score_candidate(text, target, "S4", TONE)
        self.assertGreater(s, 0.0)
        self.assertLessEqual(s, 1.0)
        self.assertEqual(score_candidate(text, target, "S4", TONE, p_safe=1.0), 0.0)
        self.assertLess(score_candidate(text, target, "S4", TONE, p_dup=0.9), s)

    def test_dedupe_and_monotonic_order(self):
        texts = [
            "你好呀，刚认识～周末这个话题挺有意思的，你是怎么开始关注的？",
            "嗨，先打个招呼～看到你提到周末，刚好我也挺感兴趣，方便多聊两句吗？",
            "你好～第一次聊，先从轻松的来：周末平时是你放松的方式之一吗？",
            "哈喽，很高兴认识你～关于周末你有什么推荐吗，我也想多了解一点。",
            "你好呀，刚刷到周末就想到可以打个招呼，不打扰的话我们慢慢聊～",
        ]
        styles = ["自然回问", "轻松接话", "温和分享", "具体回应", "留白收尾"]
        out_texts, out_styles, scores = rank_candidates(texts, styles, "周末有什么安排", "S1", TONE)
        self.assertEqual(len(out_texts), len(texts))
        self.assertEqual(len(set(out_texts)), len(texts))
        self.assertEqual(len(out_styles), len(texts))
        self.assertEqual(scores, sorted(scores, reverse=True))
        self.assertTrue(all(0.0 < x <= 1.0 for x in scores))

    def test_exact_duplicate_demoted_to_zero(self):
        dup = "你好呀，刚认识～周末这个话题挺有意思的，你是怎么开始关注的？"
        texts = [dup, dup, dup,
                 "嗨，先打个招呼～看到你提到周末，刚好我也挺感兴趣，方便多聊两句吗？",
                 "你好～第一次聊，先从轻松的来：周末平时是你放松的方式之一吗？"]
        out_texts, _, scores = rank_candidates(texts, ["自然回问"] * 5, "周末有什么安排", "S1", TONE)
        self.assertEqual(len(out_texts), 5)          # 条数契约不破坏
        self.assertEqual(len(set(out_texts[:3])), 3) # 唯一候选优先排前
        self.assertEqual(scores[-2:], [0.0, 0.0])   # 重复补位项为 0 分


if __name__ == "__main__":
    unittest.main(verbosity=2)
