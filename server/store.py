"""SQLite 持久化与脱敏审计（M4/M9 最小闭环）。

红线：audit_log 仅存 request_id、device_id、路径、状态码与 sha256 摘要，绝不写对话原文；
语料入库强制校验 license_evidence_uri 与 consent_record（04 §2.2）。
"""
from __future__ import annotations

import hashlib
import json
import os
import secrets
import sqlite3
import time
from datetime import datetime, timedelta, timezone
from typing import Any, Optional

from config import SETTINGS
from models import now_iso, sha256_text, ulid


class Store:
    def __init__(self, path: Optional[str] = None):
        self.path = path or SETTINGS.db_path
        conn = sqlite3.connect(self.path, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL")
        conn.executescript("""
        CREATE TABLE IF NOT EXISTS pairing_codes (
            code_hash TEXT PRIMARY KEY, created_at TEXT NOT NULL,
            expires_at TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, used INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS device_tokens (
            token_hash TEXT PRIMARY KEY, device_id TEXT NOT NULL,
            created_at TEXT NOT NULL, expires_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS idempotency (
            device_id TEXT NOT NULL, idem_key TEXT NOT NULL,
            response_json TEXT NOT NULL, created_at TEXT NOT NULL,
            PRIMARY KEY (device_id, idem_key)
        );
        CREATE TABLE IF NOT EXISTS conversations (
            id TEXT PRIMARY KEY, title TEXT, stage TEXT NOT NULL,
            tone_json TEXT NOT NULL, retention_days INTEGER NOT NULL,
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL, expires_at TEXT
        );
        CREATE TABLE IF NOT EXISTS messages (
            id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, role TEXT NOT NULL,
            text TEXT NOT NULL, source TEXT NOT NULL, created_at TEXT NOT NULL, stage TEXT
        );
        CREATE TABLE IF NOT EXISTS candidates (
            id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, text TEXT NOT NULL,
            style_tag TEXT NOT NULL, stage TEXT NOT NULL, origin TEXT NOT NULL,
            confidence REAL NOT NULL, retrieved_ids_json TEXT NOT NULL,
            safety_json TEXT NOT NULL, created_at TEXT NOT NULL, expires_at TEXT
        );
        CREATE TABLE IF NOT EXISTS feedback (
            id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, candidate_id TEXT NOT NULL,
            action TEXT NOT NULL, reason_codes_json TEXT NOT NULL, stage TEXT NOT NULL,
            corpus_opt_in INTEGER NOT NULL, created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS corpus_items (
            id TEXT PRIMARY KEY, text TEXT NOT NULL, source_type TEXT NOT NULL,
            source_ref TEXT NOT NULL, license_evidence_uri TEXT NOT NULL,
            consent_record TEXT NOT NULL, dedupe_hash TEXT NOT NULL,
            stage TEXT NOT NULL, scene_tags_json TEXT NOT NULL, tone_tags_json TEXT NOT NULL,
            quality_score REAL, safety_status TEXT NOT NULL,
            eligible_for_retrieval INTEGER NOT NULL, created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS audit_log (
            id TEXT PRIMARY KEY, request_id TEXT NOT NULL, device_id TEXT NOT NULL,
            path TEXT NOT NULL, status INTEGER NOT NULL, digest TEXT NOT NULL, created_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conversation_id, created_at);
        CREATE INDEX IF NOT EXISTS idx_candidates_conv ON candidates(conversation_id, created_at);
        CREATE INDEX IF NOT EXISTS idx_audit_created ON audit_log(created_at);
        """)
        conn.commit()
        self.conn = conn

    def close(self) -> None:
        self.conn.close()

    # ---------- 配对与设备令牌 ----------
    def create_pairing_code(self) -> str:
        """≥8 位、≥40bit 熵、4 分钟有效、≤5 次尝试；服务端只存哈希。"""
        alphabet = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
        code = "".join(secrets.choice(alphabet) for _ in range(9))  # 9 * ~5bit ≈ 45bit
        now = datetime.now(timezone.utc)
        with self.conn:
            self.conn.execute(
                "INSERT INTO pairing_codes(code_hash, created_at, expires_at, attempts, used) VALUES(?,?,?,0,0)",
                (sha256_text(code), now.isoformat(),
                 (now + timedelta(seconds=SETTINGS.pairing_code_ttl_seconds)).isoformat()),
            )
        return code

    def verify_pairing_code(self, code: str) -> bool:
        h = sha256_text(code)
        now = datetime.now(timezone.utc).isoformat()
        with self.conn:
            row = self.conn.execute("SELECT * FROM pairing_codes WHERE code_hash=?", (h,)).fetchone()
            if not row or row["used"] or row["expires_at"] < now or row["attempts"] >= SETTINGS.pairing_code_max_attempts:
                return False
            self.conn.execute("UPDATE pairing_codes SET attempts=attempts+1 WHERE code_hash=?", (h,))
            self.conn.execute("UPDATE pairing_codes SET used=1 WHERE code_hash=?", (h,))
        return True

    def issue_device_token(self, device_id: str) -> str:
        token = secrets.token_urlsafe(32)
        now = datetime.now(timezone.utc)
        with self.conn:
            self.conn.execute(
                "INSERT INTO device_tokens(token_hash, device_id, created_at, expires_at) VALUES(?,?,?,?)",
                (sha256_text(token), device_id, now.isoformat(),
                 (now + timedelta(seconds=SETTINGS.device_token_ttl_seconds)).isoformat()),
            )
        return token

    def verify_device_token(self, token: str, device_id: str) -> bool:
        row = self.conn.execute(
            "SELECT * FROM device_tokens WHERE token_hash=? AND device_id=?",
            (sha256_text(token), device_id),
        ).fetchone()
        if not row:
            return False
        return row["expires_at"] >= datetime.now(timezone.utc).isoformat()

    # ---------- 幂等（24h） ----------
    def get_idempotent(self, device_id: str, key: str) -> Optional[dict[str, Any]]:
        row = self.conn.execute(
            "SELECT response_json, created_at FROM idempotency WHERE device_id=? AND idem_key=?",
            (device_id, key),
        ).fetchone()
        if not row:
            return None
        if (datetime.now(timezone.utc) - datetime.fromisoformat(row["created_at"])).total_seconds() > SETTINGS.idempotency_ttl_seconds:
            return None
        return json.loads(row["response_json"])

    def put_idempotent(self, device_id: str, key: str, response: dict[str, Any]) -> None:
        with self.conn:
            self.conn.execute(
                "INSERT OR REPLACE INTO idempotency(device_id, idem_key, response_json, created_at) VALUES(?,?,?,?)",
                (device_id, key, json.dumps(response, ensure_ascii=False), now_iso()),
            )

    # ---------- 会话、消息、候选、反馈 ----------
    def upsert_conversation(self, conv_id: str, stage: str, tone: dict[str, Any], retention_days: int) -> None:
        now = now_iso()
        expires = (datetime.now(timezone.utc) + timedelta(days=retention_days)).isoformat() if retention_days else None
        with self.conn:
            self.conn.execute("""
                INSERT INTO conversations(id,title,stage,tone_json,retention_days,created_at,updated_at,expires_at)
                VALUES(?,NULL,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET stage=excluded.stage, tone_json=excluded.tone_json,
                    retention_days=excluded.retention_days, updated_at=excluded.updated_at, expires_at=excluded.expires_at
            """, (conv_id, stage, json.dumps(tone, ensure_ascii=False), retention_days, now, now, expires))

    def save_messages(self, conv_id: str, messages: list[dict[str, Any]]) -> None:
        with self.conn:
            for m in messages:
                self.conn.execute(
                    "INSERT INTO messages(id,conversation_id,role,text,source,created_at,stage) VALUES(?,?,?,?,?,?,?)",
                    (m["id"], conv_id, m["role"], m["text"], m["source"], m["createdAt"], m.get("stage")),
                )

    def get_messages(self, conv_id: str, limit: int = 100, cursor: Optional[str] = None) -> dict[str, Any]:
        limit = max(1, min(limit, 100))
        sql = "SELECT * FROM messages WHERE conversation_id=?"
        args: list[Any] = [conv_id]
        if cursor:
            sql += " AND created_at < ?"
            args.append(cursor)
        sql += " ORDER BY created_at DESC LIMIT ?"
        args.append(limit + 1)
        rows = [dict(r) for r in self.conn.execute(sql, args).fetchall()]
        has_more = len(rows) > limit
        rows = rows[:limit]
        conv = self.conn.execute("SELECT expires_at FROM conversations WHERE id=?", (conv_id,)).fetchone()
        return {"messages": list(reversed(rows)), "has_more": has_more,
                "retention_expires_at": conv["expires_at"] if conv else None}

    def save_candidates(self, rows: list[dict[str, Any]]) -> None:
        with self.conn:
            for c in rows:
                self.conn.execute("""
                    INSERT INTO candidates(id,conversation_id,text,style_tag,stage,origin,confidence,
                        retrieved_ids_json,safety_json,created_at,expires_at)
                    VALUES(?,?,?,?,?,?,?,?,?,?,?)
                """, (c["id"], c["conversationId"], c["text"], c["styleTag"], c["stage"],
                      c["origin"], c["confidence"], json.dumps(c["retrievedCorpusIds"]),
                      json.dumps(c["safetyVerdict"], ensure_ascii=False), c["createdAt"], c["expiresAt"]))

    def save_feedback(self, ev: dict[str, Any]) -> None:
        with self.conn:
            self.conn.execute("""
                INSERT INTO feedback(id,conversation_id,candidate_id,action,reason_codes_json,stage,corpus_opt_in,created_at)
                VALUES(?,?,?,?,?,?,?,?)
            """, (ev["id"], ev["conversationId"], ev["candidateId"], ev["action"],
                  json.dumps(ev["reasonCodes"]), ev["stage"], 1 if ev["corpusOptIn"] else 0, ev["createdAt"]))

    # ---------- 语料入库（管理端） ----------
    def add_corpus_item(self, item: dict[str, Any]) -> str:
        cid = ulid()
        dedupe = sha256_text("".join(item["text"].split()))
        with self.conn:
            self.conn.execute("""
                INSERT INTO corpus_items(id,text,source_type,source_ref,license_evidence_uri,consent_record,
                    dedupe_hash,stage,scene_tags_json,tone_tags_json,quality_score,safety_status,
                    eligible_for_retrieval,created_at)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, (cid, item["text"], item["sourceType"], item["sourceRef"],
                  item["licenseEvidenceUri"], json.dumps(item["consentRecord"], ensure_ascii=False),
                  dedupe, item.get("stage", "UNKNOWN"), json.dumps(item.get("sceneTags", [])),
                  json.dumps(item.get("toneTags", [])), item.get("qualityScore"),
                  item.get("safetyStatus", "pendingReview"),
                  1 if item.get("eligibleForRetrieval") else 0, now_iso()))
        return cid

    def list_approved_corpus(self) -> list[dict[str, Any]]:
        rows = self.conn.execute("""
            SELECT id, text, stage, license_evidence_uri AS licenseEvidenceUri FROM corpus_items
            WHERE safety_status='approved' AND eligible_for_retrieval=1
              AND license_evidence_uri != '' AND consent_record != '{}'
        """).fetchall()
        return [dict(r) for r in rows]

    # ---------- 脱敏审计 ----------
    def write_audit(self, request_id: str, device_id: str, path: str, status: int, digest: str) -> None:
        with self.conn:
            self.conn.execute(
                "INSERT INTO audit_log(id,request_id,device_id,path,status,digest,created_at) VALUES(?,?,?,?,?,?,?)",
                (ulid(), request_id, device_id, path, status, digest, now_iso()),
            )

    def prune_expired(self) -> None:
        now = datetime.now(timezone.utc).isoformat()
        with self.conn:
            self.conn.execute("DELETE FROM idempotency WHERE created_at < ?",
                              (datetime.now(timezone.utc) - timedelta(seconds=SETTINGS.idempotency_ttl_seconds)).isoformat())
            self.conn.execute("DELETE FROM pairing_codes WHERE expires_at < ?", (now,))
            self.conn.execute("DELETE FROM device_tokens WHERE expires_at < ?", (now,))
            self.conn.execute("DELETE FROM conversations WHERE expires_at IS NOT NULL AND expires_at < ?", (now,))
