#!/usr/bin/env python3

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


def extract_texts(payload):
    texts = []
    for item in payload.get("input", []):
        for content in item.get("content", []):
            text = content.get("text")
            if text:
                texts.append(text)
    return "\n".join(texts)


def choose_output(prompt_text):
    if "Summarize the git diff for this file" in prompt_text:
        return "This file changes local content. It updates tracked code or data. Review looks straightforward."
    if "Summarize the staged git changes" in prompt_text:
        return "- Updated tracked files\n- Added or refined repository content"
    if "Return a concise, one-line git commit message for these staged changes" in prompt_text:
        return "feat: update selected files"
    if "Return a concise, one-line git commit message that summarizes these unpushed commits" in prompt_text:
        return "refactor: consolidate local commits"
    return "Generic mock response."


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/v1/responses":
            self.send_error(404)
            return
        length = int(self.headers.get("content-length", "0"))
        body = self.rfile.read(length)
        payload = json.loads(body.decode("utf-8"))
        if self.server.request_log:
            with open(self.server.request_log, "a", encoding="utf-8") as log:
                print(json.dumps(payload), file=log)
        output_text = choose_output(extract_texts(payload))
        response = {
            "id": "resp_mock",
            "object": "response",
            "model": payload.get("model"),
            "output_text": output_text,
            "output": [
                {
                    "type": "message",
                    "role": "assistant",
                    "content": [
                        {
                            "type": "output_text",
                            "text": output_text,
                            "annotations": [],
                        }
                    ],
                }
            ],
        }
        if payload.get("model") == "mock-incomplete":
            response["status"] = "incomplete"
            response["incomplete_details"] = {"reason": "max_output_tokens"}
        encoded = json.dumps(response).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def log_message(self, format, *args):
        return


def main():
    port = int(sys.argv[1])
    server = HTTPServer(("127.0.0.1", port), Handler)
    server.request_log = sys.argv[2] if len(sys.argv) > 2 else None
    print(server.server_port, flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
