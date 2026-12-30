"""阶段 A 服务端配置（密钥只从环境变量读取，不落端、不回显、不写日志）。

对齐文档：output/final/ios-chat-copilot-phased-plan.md §3/§4、output/wave1/05-engineering-architecture.md v1.2。
"""
from __future__ import annotations

import os
from dataclasses import dataclass, field


def _load_dotenv() -> None:
    """读取同目录 .env（若存在）补充未设置的环境变量；已存在的 env 优先，不覆盖。"""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env")
    if not os.path.isfile(path):
        return
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, value = line.split("=", 1)
                key = key.strip()
                value = value.strip().strip('"').strip("'")
                if key and key not in os.environ:
                    os.environ[key] = value
    except OSError:
        pass


_load_dotenv()


@dataclass(frozen=True)
class Settings:
    host: str = os.getenv("HOST", "127.0.0.1")
    port: int = int(os.getenv("PORT", "8787"))
    db_path: str = os.getenv("DB_PATH", "chatcopilot_phase_a.sqlite3")

    # 接口与版本
    schema_version: str = "1"
    app_version: str = os.getenv("APP_VERSION", "0.1.0-phaseA")
    rule_version: str = "rules_20261226_v1"
    prompt_template_version: str = "prompt_s2_v3"

    # 时延预算（设计推导值，待真机实测；见 03-numeric-framework.md §7）
    a_p50_ms: int = 2500
    a_hard_timeout_ms: int = 8000
    a_ttft_ms: int = 2500
    a_max_retries: int = 1
    k_gen_p50_ms: int = 1200
    k_gen_hard_timeout_ms: int = 2500
    k_gen_ttft_ms: int = 1500
    k_gen_max_retries: int = 0
    context_sync_budget_ms: int = 1500

    # 上下文窗口（A 30 条·3000 字 / K 12 条·1200 字）
    a_max_messages: int = 30
    a_max_chars: int = 3000
    k_max_messages: int = 12
    k_max_chars: int = 1200
    keyboard_draft_max_chars: int = 200
    message_max_chars: int = 2000
    candidate_max_chars: int = 300
    candidate_count_a: int = 5
    candidate_count_k: int = 5
    max_retrieved_ids_a: int = 6
    max_retrieved_ids_k: int = 3

    # 幂等、限流、留存
    idempotency_ttl_seconds: int = 24 * 3600
    pairing_code_ttl_seconds: int = 4 * 60
    pairing_code_max_attempts: int = 5
    device_token_ttl_seconds: int = 30 * 24 * 3600
    rate_limit_per_min: int = 10  # A 场景 4/min；K 预生成 10/min（见 03 §6）
    default_retention_days: int = 7
    candidate_ttl_seconds: int = 30 * 60

    # 本地自测：仅绑定 127.0.0.1 时允许；绑定公网/生产必须关闭
    dev_allow_local_token: bool = os.getenv("DEV_ALLOW_LOCAL_TOKEN", "1") == "1"

    # LLM Provider：domestic_openai_compatible | deterministic_mock
    llm_provider: str = os.getenv("LLM_PROVIDER", "deterministic_mock")
    llm_base_url: str = os.getenv("LLM_BASE_URL", "")
    llm_api_key: str = os.getenv("LLM_API_KEY", "")
    llm_model: str = os.getenv("LLM_MODEL", "")
    llm_timeout_seconds: float = float(os.getenv("LLM_TIMEOUT_SECONDS", "2.5"))

    # RAG：阶段 A 默认空库（授权登记为 0，见 04 §2.2）
    rag_enabled: bool = os.getenv("RAG_ENABLED", "1") == "1"
    rag_top_k: int = 3
    rag_max_tokens: int = 600

    @property
    def is_loopback(self) -> bool:
        return self.host in ("127.0.0.1", "localhost", "::1")


SETTINGS = Settings()
