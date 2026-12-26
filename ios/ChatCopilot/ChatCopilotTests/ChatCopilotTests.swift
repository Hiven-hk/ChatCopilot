import XCTest
@testable import ChatCopilot

/// 端侧契约测试（在 Xcode 中创建 Unit Testing Bundle 后将本文件拖入即可运行）。
/// 校验 Swift 模型与 05-engineering-architecture.md §3 响应示例的字段对齐。
final class ChatCopilotTests: XCTestCase {
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    func testCandidatesResponseDecoding() throws {
        let json = """
        {
          "request_id": "9c2e",
          "conversation_id": "conv_01JQ8",
          "context_snapshot_id": "ctx_01JQ8",
          "stage": {"stage": "S2", "confidence": 0.86, "source": "model", "rationale_codes": ["INFO_EXCHANGE"]},
          "safety": {"verdict": "allow", "checked_layers": ["input_rules"], "verdict_id": "ver_01J", "rule_version": "rules_20261226_v1"},
          "candidates": [{
            "id": "cand_01JQ8", "conversationId": "conv_01JQ8",
            "text": "刚收尾一个项目，周末打算找个安静的咖啡店坐坐，你呢？",
            "styleTag": "轻松回问", "stage": "S2", "origin": "aiCloud", "confidence": 0.88,
            "retrievedCorpusIds": ["cor_000812"],
            "safetyVerdict": {"verdict": "allow", "reasonCodes": [], "ruleVersion": "rules_20261226_v1"},
            "createdAt": "2026-12-26T10:15:30+08:00", "expiresAt": "2026-12-26T10:45:30+08:00"
          }],
          "rag_status": "hit", "degraded_mode": "none",
          "model_meta": {"provider": "domestic_llm_a", "template_version": "prompt_s2_v3", "latency_ms": 2500}
        }
        """.data(using: .utf8)!
        let resp = try decoder.decode(CandidatesResponse.self, from: json)
        XCTAssertEqual(resp.stage.stage, .S2)
        XCTAssertEqual(resp.candidates.count, 1)
        XCTAssertEqual(resp.candidates[0].origin, .aiCloud)
        XCTAssertEqual(resp.ragStatus, "hit")
        XCTAssertEqual(resp.modelMeta?.latencyMs, 2500)
    }

    func testBlockingErrorDecoding() throws {
        let json = """
        {"code": 42201, "message": "对方已表达边界或拒绝，已停止推进", "request_id": "req_1",
         "retryable": false,
         "details": {"reason_codes": ["REFUSAL_STOP"], "safe_alternative": "尊重对方的节奏，先给彼此一点空间。",
                     "pause_recommendation": true}}
        """.data(using: .utf8)!
        let err = try decoder.decode(APIErrorBody.self, from: json)
        XCTAssertEqual(err.code, 42201)
        XCTAssertEqual(err.details?.safeAlternative, "尊重对方的节奏，先给彼此一点空间。")
        XCTAssertEqual(err.details?.pauseRecommendation, true)
    }

    func testDefaultConsentIsOff() {
        let flags = ConsentFlags()
        XCTAssertFalse(flags.contextUpload)
        XCTAssertFalse(flags.corpusOptIn)
        XCTAssertEqual(flags.historyRetentionDays, 7)
    }

    func testRehearsalSamplesIncludeBlockingCases() {
        let blocked = RehearsalSample.all.filter { $0.blocked }
        XCTAssertGreaterThanOrEqual(blocked.count, 2)
        XCTAssertTrue(blocked.allSatisfy { $0.showcaseCandidates.isEmpty })
    }
}
