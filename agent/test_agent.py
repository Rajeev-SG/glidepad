"""Offline checks for the sidecar's guard rails and action mapping. Run: uv run python -m unittest agent/test_agent.py"""
import os, sys, tempfile, threading, unittest
os.environ["GLIDEPAD_HOME"] = tempfile.mkdtemp()
sys.path.insert(0, os.path.dirname(__file__))
import glidepad_agent as G

class Fake:
    def __init__(self): self.ops = []
    def call(self, cancel, op, timeout=30, **kw):
        if cancel.is_set(): raise G.Cancelled()
        self.ops.append((op, kw)); return {"ok": True, "nx": 500, "ny": 500}

class Guard(unittest.TestCase):
    def test_gate(self):
        for t in ["Click the Submit button", "CONFIRM: press it", "Send the email", "Delete the file", "Pay now"]:
            self.assertTrue(G.needs_gate(t, ""), t)
        for t in ["Open Safari", "Click the search box", "Type the query"]:
            self.assertFalse(G.needs_gate(t, ""), t)
        self.assertTrue(G.needs_gate("Press keys", "pyautogui.hotkey('command','delete')"))
    def test_vet(self):
        self.assertEqual(G.vet("import time\npyautogui.click(1,2)"), "")
        for bad in ["import os", "import subprocess", "open('x')", "x.__class__", "eval('1')", "from os import path"]:
            self.assertNotEqual(G.vet(bad), "", bad)

class Shim(unittest.TestCase):
    def setUp(self):
        self.f = Fake(); G.BRIDGE = self.f; G.GHOST_DWELL = 0
    def run_code(self, code):
        s = []; G.run_script(code, threading.Event(), s); return s
    def test_click_ghosts_first(self):
        self.run_code("pyautogui.click(100, 200)")
        self.assertEqual([o for o, _ in self.f.ops], ["ghost", "click"])
        self.assertEqual(self.f.ops[1][1]["nx"], 100.0)
    def test_hotkey_and_text(self):
        self.run_code("pyautogui.hotkey('command','l')\npyautogui.write('hi')")
        self.assertEqual(self.f.ops[0], ("key", {"code": 37, "mods": 1}))
        self.assertEqual(self.f.ops[1], ("text", {"s": "hi"}))
    def test_cancel_stops_script(self):
        c = threading.Event(); c.set()
        with self.assertRaises(G.Cancelled): G.run_script("pyautogui.click(1,1)", c, [])
        self.assertEqual(self.f.ops, [])
    def test_blocked_code_never_acts(self):
        self.assertTrue(self.run_code("import os\npyautogui.click(1,1)") == [] and not self.f.ops)

if __name__ == "__main__": unittest.main()
