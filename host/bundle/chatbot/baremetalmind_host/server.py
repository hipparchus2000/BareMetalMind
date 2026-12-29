"""Programmatic HTTP server for BareMetalMind (stdlib only).
GET /health, GET /v1/models, POST /v1/chat/completions,
POST /v1/completions, POST /generate. Binds 127.0.0.1:8766 default
(Piranha uses 8765). Set BAREMETALMIND_API_KEY for Bearer auth.
Simulator backend: exact tile arithmetic, tiny memorised-world model,
not a general LLM, hardware untested."""
from __future__ import annotations
import json, os, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
MAX_TOKENS=512; MAX_BODY=1_000_000; MODEL_ID="baremetalmind-tiny-simulator"

def make_handler(backend, api_key=None):
    class Handler(BaseHTTPRequestHandler):
        protocol_version="HTTP/1.1"
        def log_message(self,*a): pass
        def _send(self,code,obj):
            body=json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type","application/json")
            self.send_header("Content-Length",str(len(body)))
            self.end_headers(); self.wfile.write(body)
        def _authed(self):
            return (not api_key) or self.headers.get("Authorization","")==f"Bearer {api_key}"
        def do_GET(self):
            if self.path in ("/health","/"):
                self._send(200,{"status":"ok","backend":backend.name,"model":MODEL_ID,
                                "hardware":backend.status().get("hardware",False)})
            elif self.path=="/v1/models":
                self._send(200,{"object":"list","data":[{"id":MODEL_ID,"object":"model","owned_by":"lenaos-team"}]})
            else:
                self._send(404,{"error":{"message":"not found","type":"invalid_request"}})
        def do_POST(self):
            if not self._authed():
                self._send(401,{"error":{"message":"unauthorized","type":"auth"}}); return
            try: length=int(self.headers.get("Content-Length",0))
            except ValueError: length=0
            if length<=0 or length>MAX_BODY:
                self._send(400,{"error":{"message":"bad body size","type":"invalid_request"}}); return
            try: req=json.loads(self.rfile.read(length))
            except (ValueError,UnicodeDecodeError):
                self._send(400,{"error":{"message":"invalid JSON","type":"invalid_request"}}); return
            n=req.get("max_tokens",48)
            if not isinstance(n,int) or n<1 or n>MAX_TOKENS:
                self._send(400,{"error":{"message":f"max_tokens 1..{MAX_TOKENS}","type":"invalid_request"}}); return
            if self.path=="/v1/chat/completions":
                msgs=req.get("messages")
                if not isinstance(msgs,list) or not msgs:
                    self._send(400,{"error":{"message":"messages required","type":"invalid_request"}}); return
                prompt=" ".join(str(m.get("content","")) for m in msgs if isinstance(m,dict))
            elif self.path in ("/v1/completions","/generate"):
                prompt=req.get("prompt","")
                if not isinstance(prompt,str) or not prompt:
                    self._send(400,{"error":{"message":"prompt required","type":"invalid_request"}}); return
            else:
                self._send(404,{"error":{"message":"not found","type":"invalid_request"}}); return
            try: text=backend.generate_text(prompt,n=n)
            except Exception as e:
                self._send(501,{"error":{"message":str(e),"type":"backend"}}); return
            now=int(time.time())
            if self.path=="/generate":
                self._send(200,{"text":text,"model":MODEL_ID,"backend":backend.name})
            elif self.path=="/v1/chat/completions":
                self._send(200,{"id":f"chatcmpl-{now}","object":"chat.completion","created":now,
                    "model":MODEL_ID,"choices":[{"index":0,"finish_reason":"stop",
                    "message":{"role":"assistant","content":text}}],
                    "usage":{"prompt_tokens":len(prompt),"completion_tokens":len(text)}})
            else:
                self._send(200,{"id":f"cmpl-{now}","object":"text_completion","created":now,
                    "model":MODEL_ID,"choices":[{"index":0,"finish_reason":"stop","text":text}],
                    "usage":{"prompt_tokens":len(prompt),"completion_tokens":len(text)}})
    return Handler

def serve(backend,host="127.0.0.1",port=8766,api_key=None):
    if api_key is None: api_key=os.environ.get("BAREMETALMIND_API_KEY") or None
    httpd=ThreadingHTTPServer((host,port),make_handler(backend,api_key))
    print(f"BareMetalMind server http://{host}:{port} backend={backend.name} "
          f"auth={'on' if api_key else 'off (localhost only recommended)'}")
    print("POST /v1/chat/completions  POST /generate  GET /health")
    try: httpd.serve_forever()
    except KeyboardInterrupt: pass
    finally: httpd.server_close()
    return 0
