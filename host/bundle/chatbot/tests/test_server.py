import json,os,sys,threading,unittest,urllib.request,urllib.error
sys.path.insert(0,os.path.join(os.path.dirname(__file__),".."))
from http.server import ThreadingHTTPServer
from baremetalmind_host.backend import SimulatorBackend
from baremetalmind_host.server import make_handler
class T(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv=ThreadingHTTPServer(("127.0.0.1",0),make_handler(SimulatorBackend(),api_key="k"))
        cls.port=cls.srv.server_address[1]
        threading.Thread(target=cls.srv.serve_forever,daemon=True).start()
    @classmethod
    def tearDownClass(cls): cls.srv.shutdown()
    def req(self,path,data=None,key="k"):
        r=urllib.request.Request(f"http://127.0.0.1:{self.port}{path}",
            data=json.dumps(data).encode() if data is not None else None,
            headers={"Content-Type":"application/json","Authorization":f"Bearer {key}"})
        try:
            with urllib.request.urlopen(r) as resp: return resp.status,json.loads(resp.read())
        except urllib.error.HTTPError as e: return e.code,json.loads(e.read())
    def test_health(self):
        c,b=self.req("/health"); self.assertEqual(c,200); self.assertFalse(b["hardware"])
    def test_models(self):
        c,b=self.req("/v1/models"); self.assertEqual(b["data"][0]["id"],"baremetalmind-tiny-simulator")
    def test_chat(self):
        c,b=self.req("/v1/chat/completions",{"messages":[{"role":"user","content":"hello"}]})
        self.assertEqual(b["choices"][0]["message"]["content"],"hello jeff.")
    def test_generate(self):
        c,b=self.req("/generate",{"prompt":"capital of wales"})
        self.assertEqual(b["text"],"cardiff.")
    def test_auth(self):
        c,b=self.req("/generate",{"prompt":"hello"},key="wrong"); self.assertEqual(c,401)
    def test_bounds(self):
        c,b=self.req("/generate",{"prompt":"hello","max_tokens":9999}); self.assertEqual(c,400)
    def test_404(self):
        c,b=self.req("/nope",{"prompt":"hello"}); self.assertEqual(c,404)
if __name__=="__main__": unittest.main()
