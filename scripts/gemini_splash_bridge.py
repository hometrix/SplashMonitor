#!/usr/bin/env python3
"""
Puente ligero Gemini REST API -> Splash OpenAI API (/v1/chat/completions).
Permite conectar Antigravity CLI (`agy`) y Antigravity IDE con el motor local Splash.
"""
from __future__ import annotations

import http.server
import json
import os
import sys
import urllib.error
import urllib.request

SPLASH_BASE = os.environ.get("SPLASH_BASE_URL", "http://127.0.0.1:8005/v1").rstrip("/")
SPLASH_MODEL = os.environ.get("SPLASH_MODEL", "auto")
SPLASH_API_KEY = os.environ.get("SPLASH_API_KEY", "").strip()
LISTEN_HOST = os.environ.get("BRIDGE_HOST", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("BRIDGE_PORT", "8006"))

_NO_PROXY_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def _auth_headers(extra: dict[str, str] | None = None) -> dict[str, str]:
    headers = dict(extra or {})
    if SPLASH_API_KEY:
        headers["Authorization"] = f"Bearer {SPLASH_API_KEY}"
    return headers


def resolve_splash_model() -> str:
    if SPLASH_MODEL and SPLASH_MODEL.lower() != "auto":
        return SPLASH_MODEL
    try:
        req = urllib.request.Request(f"{SPLASH_BASE}/models", headers=_auth_headers(), method="GET")
        with _NO_PROXY_OPENER.open(req, timeout=2.0) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            models = data.get("data") or []
            if models and isinstance(models[0], dict) and models[0].get("id"):
                return models[0]["id"]
    except Exception:
        pass
    return "default"


def gemini_to_openai_messages(body: dict) -> list[dict]:
    msgs: list[dict] = []
    sys_inst = body.get("systemInstruction")
    if isinstance(sys_inst, dict):
        parts = sys_inst.get("parts") or []
        sys_text = "\n".join(
            p.get("text", "") for p in parts if isinstance(p, dict) and p.get("text")
        )
        if sys_text:
            msgs.append({"role": "system", "content": sys_text})

    for item in body.get("contents") or []:
        if not isinstance(item, dict):
            continue
        role = item.get("role", "user")
        if role == "model":
            role = "assistant"
        parts = item.get("parts") or []
        text_chunks: list[str] = []
        tool_calls: list[dict] = []
        tool_responses: list[dict] = []

        for idx, p in enumerate(parts):
            if not isinstance(p, dict):
                continue
            if "text" in p and not p.get("thought", False):
                text_chunks.append(p["text"])
            elif "functionCall" in p:
                fc = p["functionCall"] or {}
                tool_calls.append({
                    "id": fc.get("id") or f"call_{idx}",
                    "type": "function",
                    "function": {
                        "name": fc.get("name", ""),
                        "arguments": json.dumps(fc.get("args", {})),
                    },
                })
            elif "functionResponse" in p:
                fr = p["functionResponse"] or {}
                tool_responses.append({
                    "role": "tool",
                    "tool_call_id": fr.get("id") or f"call_{idx}",
                    "content": json.dumps(fr.get("response", {})),
                })

        if tool_responses:
            msgs.extend(tool_responses)
        else:
            msg: dict = {
                "role": role,
                "content": "\n".join(text_chunks) if text_chunks else "",
            }
            if tool_calls and role == "assistant":
                msg["tool_calls"] = tool_calls
            msgs.append(msg)
    return msgs


def gemini_tools_to_openai(body: dict) -> list[dict] | None:
    tools: list[dict] = []
    for t in body.get("tools") or []:
        if not isinstance(t, dict):
            continue
        for fd in t.get("functionDeclarations") or []:
            if not isinstance(fd, dict):
                continue
            params = (
                fd.get("parameters")
                or fd.get("parametersJsonSchema")
                or {"type": "object", "properties": {}}
            )
            tools.append({
                "type": "function",
                "function": {
                    "name": fd.get("name", ""),
                    "description": fd.get("description", ""),
                    "parameters": params,
                },
            })
    return tools or None


class BridgeHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _send_json(self, code: int, obj: dict) -> None:
        out = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(out)

    def do_GET(self) -> None:
        model = resolve_splash_model()
        self._send_json(200, {"models": [{"name": f"models/{model}", "displayName": model}]})

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(length).decode("utf-8", "replace")
        body = json.loads(raw) if raw else {}

        if ":countTokens" in self.path:
            approx = max(1, len(raw) // 4)
            self._send_json(200, {"totalTokens": approx})
            return

        model = resolve_splash_model()
        is_sse = "alt=sse" in self.path or "streamGenerateContent" in self.path
        oai_payload: dict = {
            "model": model,
            "messages": gemini_to_openai_messages(body),
            "stream": is_sse,
        }
        gen_cfg = body.get("generationConfig") or {}
        if "temperature" in gen_cfg:
            oai_payload["temperature"] = gen_cfg["temperature"]
        if "maxOutputTokens" in gen_cfg:
            oai_payload["max_tokens"] = min(int(gen_cfg["maxOutputTokens"]), 16384)
        tools = gemini_tools_to_openai(body)
        if tools:
            oai_payload["tools"] = tools

        req = urllib.request.Request(
            f"{SPLASH_BASE}/chat/completions",
            data=json.dumps(oai_payload).encode("utf-8"),
            headers=_auth_headers({"Content-Type": "application/json"}),
            method="POST",
        )

        try:
            if is_sse:
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("Connection", "close")
                self.end_headers()

                with _NO_PROXY_OPENER.open(req, timeout=300) as resp:
                    for line in resp:
                        s = line.decode("utf-8", "replace").strip()
                        if not s.startswith("data: "):
                            continue
                        data_str = s[6:]
                        if data_str == "[DONE]":
                            break
                        chunk = json.loads(data_str)
                        choice = (chunk.get("choices") or [{}])[0]
                        delta = choice.get("delta") or {}
                        finish = choice.get("finish_reason")
                        parts: list[dict] = []
                        if delta.get("reasoning_content"):
                            parts.append({"text": delta["reasoning_content"], "thought": True})
                        if delta.get("content"):
                            parts.append({"text": delta["content"]})
                        if delta.get("tool_calls"):
                            for tc in delta["tool_calls"]:
                                fn = tc.get("function") or {}
                                if fn.get("name"):
                                    try:
                                        args = json.loads(fn.get("arguments") or "{}")
                                    except Exception:
                                        args = {}
                                    parts.append({
                                        "functionCall": {
                                            "name": fn["name"],
                                            "args": args,
                                        }
                                    })
                        gem_chunk: dict = {
                            "candidates": [{
                                "content": {"role": "model", "parts": parts or [{"text": ""}]},
                                **({"finishReason": "STOP"} if finish else {}),
                            }]
                        }
                        if chunk.get("usage"):
                            u = chunk["usage"]
                            gem_chunk["usageMetadata"] = {
                                "promptTokenCount": u.get("prompt_tokens", 0),
                                "candidatesTokenCount": u.get("completion_tokens", 0),
                                "totalTokenCount": u.get("total_tokens", 0),
                            }
                        payload = f"data: {json.dumps(gem_chunk)}\r\n\r\n".encode("utf-8")
                        self.wfile.write(payload)
                        self.wfile.flush()
            else:
                with _NO_PROXY_OPENER.open(req, timeout=300) as resp:
                    oai_resp = json.loads(resp.read().decode("utf-8"))
                msg = (oai_resp.get("choices") or [{}])[0].get("message") or {}
                text = msg.get("content") or ""
                gem_resp = {
                    "candidates": [{
                        "content": {"role": "model", "parts": [{"text": text}]},
                        "finishReason": "STOP",
                    }]
                }
                self._send_json(200, gem_resp)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except urllib.error.HTTPError as e:
            err_body = e.read().decode("utf-8", "replace")
            try:
                self._send_json(e.code, {"error": {"code": e.code, "message": err_body}})
            except (BrokenPipeError, ConnectionResetError):
                pass
        except Exception as e:
            try:
                self._send_json(502, {"error": {"code": 502, "message": str(e)}})
            except (BrokenPipeError, ConnectionResetError):
                pass

    def log_message(self, *args) -> None:
        pass


if __name__ == "__main__":
    srv = http.server.ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), BridgeHandler)
    print(
        f"Gemini->Splash Bridge activo en http://{LISTEN_HOST}:{LISTEN_PORT} -> {SPLASH_BASE} (modelo: {SPLASH_MODEL})",
        flush=True,
    )
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
