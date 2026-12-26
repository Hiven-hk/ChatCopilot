"""启动入口：python -m server.run [--print-pairing-code]"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from app import Gateway, make_server  # noqa: E402
from config import SETTINGS  # noqa: E402


def main() -> None:
    gateway = Gateway()
    if "--print-pairing-code" in sys.argv:
        code = gateway.store.create_pairing_code()
        print(f"一次性配对码（{SETTINGS.pairing_code_ttl_seconds}s 有效，最多 {SETTINGS.pairing_code_max_attempts} 次）：{code}")
        return
    gateway.store.prune_expired()
    server = make_server(gateway)
    print(f"Phase A Gateway 已启动：http://{SETTINGS.host}:{SETTINGS.port}")
    print(f"provider={SETTINGS.llm_provider} | rule_version={SETTINGS.rule_version} | db={SETTINGS.db_path}")
    print("生产部署须置于 TLS 1.2+ 反向代理之后，并设置 DEV_ALLOW_LOCAL_TOKEN=0。")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        gateway.store.close()


if __name__ == "__main__":
    main()
