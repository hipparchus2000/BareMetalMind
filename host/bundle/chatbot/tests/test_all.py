import os,sys,unittest
sys.path.insert(0,os.path.join(os.path.dirname(__file__),".."))
from baremetalmind_host.backend import SimulatorBackend
class T(unittest.TestCase):
    @classmethod
    def setUpClass(cls): cls.b=SimulatorBackend()
    def test_hello(self): self.assertEqual(self.b.generate_text("hello"),"hello jeff.")
    def test_cardiff(self): self.assertEqual(self.b.generate_text("capital of wales"),"cardiff.")
    def test_count(self): self.assertEqual(self.b.generate_text("count to three"),"one two three.")
    def test_what(self): self.assertIn("baremetalmind",self.b.generate_text("what are you"))
    def test_case_punct(self): self.assertEqual(self.b.generate_text("Hello!"),"hello jeff.")
    def test_status(self): self.assertFalse(self.b.status()["hardware"])
if __name__=="__main__": unittest.main()
