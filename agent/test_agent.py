"""Offline checks for the sidecar's guard rails and action mapping. Run: uv run python -m unittest agent/test_agent.py"""
import os, sys, tempfile, threading, time, unittest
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
            self.assertTrue(G.static_gate("", t, ""), t)
        for t in ["Open Safari", "Click the search box", "Type the query"]:
            self.assertFalse(G.static_gate("", t, ""), t)
        self.assertTrue(G.static_gate("", "Press keys", "pyautogui.hotkey('command','delete')"))
    def test_empty_intent_still_checked(self):
        # the model left the intent blank: a click must still go to the classifier, typing/opening must not
        self.assertTrue(G.can_commit("pyautogui.click(5,5)"))
        self.assertTrue(G.can_commit("pyautogui.press('return')"))
        for bad in ("pyautogui.mouseDown();pyautogui.mouseUp()","pyautogui.keyDown('enter')","pyautogui.write('a\\n')","p=pyautogui.click\np()","pyautogui.press('space')","pyautogui.scroll(-pyautogui.click(5,5))","pyautogui.moveTo(pyautogui.click(),1)","pyautogui.write(pyautogui.click() or 'a')","foo.write('a')","pyautogui.write('a\\x0bb')","pyautogui.write('a\\u2028b')","pyautogui.write('a\\tb')","x("):
            self.assertTrue(G.can_commit(bad), bad)
        self.assertFalse(G.can_commit("pyautogui.write('hi')\nopen_app('Safari')\npyautogui.scroll(3)"))
    def test_vet(self):
        self.assertEqual(G.vet("import time\npyautogui.click(1,2)"), "")
        for bad in ["import os", "import subprocess", "open('x')", "x.__class__", "eval('1')", "from os import path"]:
            self.assertNotEqual(G.vet(bad), "", bad)
    def test_no_escape(self):
        # second-review finding: builtins like __loader__ reached real modules; also frame-walking without underscores
        for bad in ["__loader__.load_module('posix').system('true')", "__builtins__", "_x = 1",
                    "g = (i for i in [1])\ng.gi_frame.f_back.f_globals", "'{0.gi_frame}'.format(g)", "str.mro()",
                    "from time import __class__ as ty", "from time import sleep",
                    "match str:\n    case ty(__base__=o): pass", "match x:\n    case y(mro=m): pass",
                    "def f(): pass", "lambda: 1", "with x: pass", "class A: pass", "import time as _t",
                    "try:\n    pass\nexcept Exception as _e:\n    pass", "f(_x=1)", "(y := 1)"]:
            self.assertNotEqual(G.vet(bad), "", bad)
        marker = os.path.join(tempfile.mkdtemp(), "pwned")
        G.BRIDGE = Fake()
        for code in ["__loader__.load_module('posix').system('touch %s')" % marker,
                     "[c for c in ().__class__.__base__.__subclasses__()]",
                     "print(loader)", "print(type(1))"]:
            out = G.run_script(code, threading.Event(), [])
            self.assertTrue(out.startswith("ERROR") or "not defined" in out or "Error" in out, (code, out))
        self.assertFalse(os.path.exists(marker))
        self.assertIn("3", G.run_script("print(len([1,2,3]))", threading.Event(), []))
    def test_caps_and_watchdog(self):
        for bad in ["x = 10 ** 9", "x = 1 << 40"]:
            self.assertNotEqual(G.vet(bad), "", bad)
        G.BRIDGE = Fake()
        self.assertIn("too large", G.run_script("for i in range(10**1):\n    pass\nrange(100000)", threading.Event(), []) + G.run_script("x = range(100000)", threading.Event(), []))
        # one long built-in call never yields a line event: Stop must still end it, by ending the sidecar
        import subprocess
        prog = ("import os,sys,tempfile,threading; os.environ['GLIDEPAD_HOME']=tempfile.mkdtemp(); sys.path.insert(0,%r);"
                # stand-in for any call that blocks inside C: input() on a pipe that never closes
                "import glidepad_agent as G, builtins; G.vet=lambda c: ''; G.SAFE_BUILTINS.add('input');"
                "e=threading.Event(); threading.Timer(0.2,e.set).start();"
                "G.run_script('x = input()', e, []); print('survived')") % os.path.dirname(__file__)
        t0 = time.monotonic()
        rfd, wfd = os.pipe()   # keep the write end open so input() blocks for good
        try:
            p = subprocess.Popen([sys.executable, "-c", prog], stdin=rfd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            out, err = p.communicate(timeout=30)
        finally:
            os.close(rfd); os.close(wfd)
        r = subprocess.CompletedProcess(p.args, p.returncode, out, err)
        self.assertEqual(r.returncode, 3, r.stdout + r.stderr)
        self.assertLess(time.monotonic() - t0, 10)

    def test_stop_wins(self):
        # second-review follow-ups: model code can't reach the cancel flag, and can't outrun Stop or the step limit
        G.BRIDGE = Fake()
        for bad in ["pyautogui.cancel.clear()", "pyautogui._cancel.clear()", "try:\n    pass\nexcept:\n    pass"]:
            self.assertNotEqual(G.vet(bad), "", bad) if "cancel" not in bad or "_" in bad else None
            out = G.run_script(bad, threading.Event(), [])
            self.assertIn("ERROR", out, bad)
        ev = threading.Event()
        threading.Timer(0.3, ev.set).start()
        t0 = time.monotonic()
        with self.assertRaises(G.Cancelled):
            G.run_script("while True:\n    try:\n        x = 1\n    except Exception:\n        pass", ev, [])
        self.assertLess(time.monotonic() - t0, 2)
        old, G.STEP_LIMIT_S = G.STEP_LIMIT_S, 0.3
        try:
            self.assertIn("took longer", G.run_script("while True:\n    pass", threading.Event(), []))
        finally:
            G.STEP_LIMIT_S = old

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
