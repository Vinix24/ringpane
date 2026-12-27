"""Tests for mac/ringpane. No audio, no tmux and no Claude needed: everything that touches the Mac has a stand-in here.

    python3 -m unittest discover tests"""
import array
import contextlib
import http.client
import io
import json
import os
import sys
import tempfile
import threading
import time
import types
import unittest
import wave
from pathlib import Path
from unittest import mock

SOURCE = Path(__file__).resolve().parent.parent / "mac" / "ringpane"
R = types.ModuleType("ringpane")
R.__file__ = str(SOURCE)
sys.modules["ringpane"] = R
exec(compile(SOURCE.read_text(encoding="utf-8"), str(SOURCE), "exec"), R.__dict__)

RULE = "─" * 60
WRITER = {"id": "writer", "tmux": "writer", "cwd": "~/writer", "start": ["start-writer"]}


def screen(field, above=("● Done.",), below=("  ? for shortcuts",)):
    return "\n".join([*above, "", RULE, field, RULE, *below])


class Base(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        for name, value in {"CONFIG": self.home / "config", "STATE": self.home / "state", "LINE_FILE": self.home / "config" / "line.json"}.items():
            self.patch(name, value)
        (self.home / "state").mkdir()
        # Nothing may start a real program, unless a test says how it answers.
        self.patch("sh", mock.Mock(side_effect=AssertionError("a real program")))
        self.patch("quiet", mock.Mock(side_effect=AssertionError("a real program")))
        self.settings(agents=[WRITER, {"id": "planner", "name": "The Planner", "tmux": "planner"}])

    def patch(self, name, value):
        p = mock.patch.object(R, name, value)
        p.start()
        self.addCleanup(p.stop)
        return value

    def settings(self, **fields):
        self.now = {**getattr(self, "now", {}), **fields}
        R.write_json(R.CONFIG / "config.json", self.now)


class Settings(Base):
    def test_phone_book(self):
        self.assertEqual([(a.id, a.name) for a in R.agents()], [("writer", "Writer"), ("planner", "The Planner")])
        self.settings(agents=[{"id": i, "tmux": "x"} for i in ("Writer", "a b", "-x", "a1", "", "good-one")])
        self.assertEqual([a.id for a in R.agents()], ["good-one"])

    def test_wrong_settings_stop_everything(self):
        for wrong in ({"agents": "x"}, {"agents": [{"id": "a"}]}, {"http_port": "10990"}, {"http_port": 80}, {"call_seconds": True}, {"language": "xx"}, {"never": "servers"}, {"never": [""]}, {"line_output": None}, {"claude_dirs": "~/.claude"}, {"claude_dirs": None}, {"language": ["en"]}, {"voice": 1},
                      {"agents": [{"id": "a", "tmux": "a", "start": "claude"}]}, {"agents": [{"id": "a", "tmux": "a", "cwd": 1}]}):
            before = dict(self.now)
            self.settings(**wrong)
            with self.subTest(wrong), self.assertRaisesRegex(R.Refused, next(iter(wrong))):
                R.agents()
            self.now = before

    def test_never_wins_from_the_phone_book(self):
        agents = [{"id": "ops", "tmux": "x"}, {"id": "shop", "tmux": "client-shop"}, {"id": "diary", "tmux": "d", "cwd": "~/Private/diary"}, {"id": "privately", "tmux": "p", "cwd": "~/Privately"}]
        self.settings(agents=agents)
        self.assertEqual(len(R.agents()), 4)
        self.settings(never=["OPS", "client-*", "~/Private"])
        self.assertEqual([a.id for a in R.agents()], ["privately"])
        self.assertIsNone(R.find_agent("shop"))

    def test_a_folder_is_the_same_folder_in_other_letters(self):
        self.settings(agents=[{"id": "diary", "tmux": "d", "cwd": "~/Private/diary"}], never=["~/private"])
        self.assertEqual(R.agents(), [])

    def test_a_typing_error_is_not_an_empty_phone_book(self):
        (R.CONFIG / "config.json").write_text('{"agents": [],}', encoding="utf-8")
        with self.assertRaisesRegex(R.Refused, "not valid JSON"):
            R.agents()
        (R.CONFIG / "config.json").unlink()
        self.assertEqual(R.agents(), [])

    def test_only_the_tmux_session_with_exactly_that_name(self):
        """tmux opens "ops" too when the settings say "ops:0"."""
        (self.home / "claude" / "sessions").mkdir(parents=True)
        R.write_json(self.home / "claude" / "sessions" / "7.json", {"tmux": "ops:0.%3", "sessionId": "s", "cwd": "/x"})
        self.settings(agents=[{"id": "one", "tmux": "ops"}, {"id": "two", "tmux": "ops:0"}], claude_dirs=[str(self.home / "claude")])
        self.patch("alive", lambda pid: True)
        self.patch("sh", lambda argv, timeout=60: (0, "%3 ops\n"))
        self.assertEqual([len(R.talks(a)) for a in R.agents()], [1, 0])

    def test_waking_says_why_it_cannot(self):
        agent = R.agents()[0]
        self.patch("sh", lambda argv, timeout=60: (0, "") if argv[1] == "has-session" else self.fail("started a second session"))
        with self.assertRaisesRegex(R.Refused, "Claude does not run in it"):
            R.wake(agent)

    def test_never_counts_for_where_the_session_really_works(self):
        agent = R.agents()[1]
        talk = R.Talk(agent, "%1", 5, "s")
        self.patch("talks", lambda a: [(talk, {"cwd": "/srv/production/app"})])
        self.assertEqual(R.talk_of(agent), talk)
        self.settings(never=["/srv/production"])
        with self.assertRaisesRegex(R.Refused, "nobody may call"):
            R.talk_of(agent)
        self.patch("talks", lambda a: [(talk, {})])
        with self.assertRaisesRegex(R.Refused, "not visible in which folder"):
            R.talk_of(agent)

    def test_a_session_in_another_folder_or_two_sessions(self):
        agent = R.agents()[0]
        self.patch("talks", lambda a: [(R.Talk(a, "%1", 5, "s"), {"cwd": "/elsewhere"})])
        with self.assertRaisesRegex(R.Refused, "another folder"):
            R.talk_of(agent)
        (self.home / "Work" / "deep").mkdir(parents=True)
        self.settings(agents=[{**WRITER, "cwd": str(self.home / "Work")}])
        for works_in, right in (("Work", True), ("Work/deep", True), ("Workshop", False), ("work/deep", (self.home / "work").exists()), ("", False)):
            self.patch("talks", lambda a, w=works_in: [(R.Talk(a, "%1", 5, "s"), {"cwd": str(self.home / w)})])
            with self.subTest(works_in), contextlib.nullcontext() if right else self.assertRaisesRegex(R.Refused, "another folder"):
                R.talk_of(R.agents()[0])
        self.patch("talks", lambda a: [(R.Talk(a, "%1", 5, "s"), {}), (R.Talk(a, "%2", 6, "t"), {})])
        with self.assertRaisesRegex(R.Refused, "more than one"):
            R.talk_of(agent)

    def test_check_says_what_is_missing(self):
        self.patch("sh", lambda argv, timeout=60: (0, "BlackHole 2ch\nRingpaneMic \n") if argv[0] == "SwitchAudioSource" else (1, ""))
        self.settings(never=["writer"])
        out = io.StringIO()
        with contextlib.redirect_stdout(out), mock.patch.object(R.shutil, "which", lambda tool, path=None: None if tool == "ringpane" else tool):
            self.assertEqual(R.cmd_check(), 1)
        lines = {line[9:]: line[:7].strip() for line in out.getvalue().splitlines()}
        self.assertEqual(lines["audio device BlackHole 2ch"], "ok")
        self.assertEqual(lines["audio device RingpaneMic "], "ok")
        self.assertEqual(lines["audio device RingpaneMic Mirror"], "missing")
        self.assertEqual(lines["no agent is on the list of sessions nobody may call"], "missing")
        self.assertEqual((lines["tmux"], lines["ringpane is on your path"]), ("ok", "missing"))

    def test_the_tone_starts_at_once_unless_an_announcement_runs(self):
        played = self.patch("quiet", mock.Mock())
        for after in (0, 4):
            R.ring(after)
            with wave.open(played.call_args.args[0][1]) as w:
                sound = array.array("h", w.readframes(5 * w.getframerate()))
                first = next(i for i, x in enumerate(sound) if x) / w.getframerate()
            self.assertAlmostEqual(first, after, places=2)
        R.stop_tone()


class Screen(Base):
    def test_the_input_field(self):
        for text, expected in (
                (screen("❯\xa0"), ""), (screen("❯"), ""),
                (screen("❯\xa0half a sentence"), "half a sentence"),
                (screen("❯\xa0\x1b[2mTry \"fix the tests\"\x1b[0m"), ""),                     # a suggestion of Claude
                (screen("❯\xa0one\n  two"), "one\n  two"),
                (screen("!\xa0"), "!"), (screen("!\xa0ls"), "!"),                              # this goes to the shell, so it is never empty
                (screen("❯\xa0", below=("  ❯ 1. Yes", "    2. No")), None),                   # a question
                (screen("❯\xa0", above=("  Send or clear your message to answer",)), None),
                ("some program", None), ("", None), (screen("no prompt here"), None)):
            with self.subTest(text[-40:]):
                self.assertEqual(R.input_field(text), expected)

    def test_a_long_text_shows_only_its_end(self):
        text = "\n".join(["─── ↑ 3 more ───", "  the end of it", RULE])
        self.assertTrue(R.input_field(text).startswith("…"))

    def test_the_call_bar(self):
        talk = R.Talk(R.agents()[0], "%1", 5, "s")
        for bottom, expected in (("  ✔ Call · listening · ctrl+x m to mute", True), ("❯ what does Call · listening mean", False), ("  ? for shortcuts", False)):
            self.patch("sh", lambda argv, timeout=60, b=bottom: (0, f"text\n{b}\n"))
            self.assertEqual(R.on_call(talk), expected, bottom)

    def test_nothing_is_typed_while_a_question_is_open(self):
        talk = R.Talk(R.agents()[0], "%1", 5, "s")
        self.patch("alive", lambda pid: True)
        self.patch("status_of", lambda pid: "waiting")
        with self.assertRaisesRegex(R.Refused, "open question"):        # and `sh` was never called, see setUp
            R.field_of(talk)


class Typing(Base):
    """A small terminal: it knows its field, and who touched it when."""

    def setUp(self):
        super().setUp()
        self.talk = R.Talk(R.agents()[0], "%1", 5, "s")
        self.field, self.sent, self.touched, self.meddle = "", [], 100, None
        self.patch("alive", lambda pid: True)
        self.patch("status_of", lambda pid: "idle")
        self.patch("sh", self.tmux)

    def tmux(self, argv, timeout=60):
        if argv[1] == "capture-pane":
            return 0, screen(f"❯\xa0{self.field}")
        if argv[1] == "display-message":
            return 0, "0\n" if argv[-1] == "#{pane_in_mode}" else f"0/{len(self.field)}/1/{self.touched}\n"
        assert argv[1] == "if-shell", argv
        if f",{len(self.field) and '0/' + str(len(self.field)) or '0/0'}/1/{self.touched}}}" not in argv[5]:
            return 0, "moved"
        keys = argv[6].split("%1 ", 1)[1]
        if keys == "Enter":
            self.sent.append(self.field)
            self.field = ""
        else:
            self.field += keys[len("-l '"):-1]
            if self.meddle:
                self.meddle()
        return 0, ""

    def test_types_and_sends(self):
        R.type_text(self.talk, "/voice call")
        self.assertEqual(self.sent, ["/voice call"])

    def test_leaves_your_text_alone(self):
        self.field = "half a sentence"
        with self.assertRaisesRegex(R.Refused, "still text"):
            R.type_text(self.talk, "/voice call")
        self.assertEqual((self.field, self.sent), ("half a sentence", []))

    def test_does_not_send_what_somebody_else_typed_along(self):
        self.meddle = lambda: setattr(self, "field", self.field + " and delete it")
        with mock.patch.object(R.time, "monotonic", side_effect=(n / 2 for n in range(1000))), self.assertRaisesRegex(R.Refused, "something else"):
            R.type_text(self.talk, "/voice call")
        self.assertEqual(self.sent, [])

    def test_waits_for_somebody_who_is_typing(self):
        self.touched = int(time.time())
        with mock.patch.object(R.time, "monotonic", side_effect=(n for n in range(1000))), self.assertRaisesRegex(R.Refused, "keeps changing"):
            R.type_text(self.talk, "/voice call")
        self.assertEqual((self.field, self.sent), ("", []))

    def test_never_types_what_could_answer_a_question(self):
        for text in ("1", "yes", "Y", "a\nb", "it's", "a\rb", "a\tb", "\x1b"):
            with self.subTest(text), self.assertRaisesRegex(R.Refused, "answer a question"):
                R.type_text(self.talk, text)
        self.assertEqual(self.sent, [])

    def test_the_briefing_names_no_command_the_agent_cannot_find(self):
        with mock.patch.object(R.time, "sleep"), mock.patch.object(R.shutil, "which", return_value=None):
            R.brief(self.talk, ["writer", "planner"])
        self.assertNotIn("connect", self.sent[0])
        self.assertIn("buttons in the app", self.sent[0])

    def test_the_briefing_is_safe_to_type_and_comes_once(self):
        with mock.patch.object(R.time, "sleep"), mock.patch.object(R.shutil, "which", return_value="/bin/ringpane"):
            R.brief(self.talk, ["writer", "planner"])
            R.brief(self.talk, ["writer", "planner"])
        self.assertEqual(len(self.sent), 1)
        self.assertIn("ringpane connect <id>. The ids are: planner.", self.sent[0])
        self.assertIn("Writer is on the line", self.sent[0])

    def test_the_briefing_survives_a_name_that_cannot_be_typed(self):
        talk = self.talk._replace(agent=self.talk.agent._replace(name="Yara's 2nd"))
        with mock.patch.object(R.time, "sleep"), mock.patch.object(R.shutil, "which", return_value="/bin/ringpane"):
            R.brief(talk, ["writer", "daily"])
        self.assertIn("this session", self.sent[0])
        self.assertIn("ringpane list", self.sent[0])


class HangingUp(Base):
    """An update of Claude Code may change the look of the call bar. macOS still says who uses the microphone."""

    def setUp(self):
        super().setUp()
        self.talk = R.Talk(R.agents()[0], "%1", 10, "s")
        self.bar, self.microphone, self.keys, self.works = "", True, [], True
        for name, value in {"bottom_lines": lambda t: self.bar, "listens": lambda t: self.microphone, "unclear": lambda t: False, "leave_copy_mode": lambda t: None, "alive": lambda pid: True,
                            "sh": self.sh, "wait_for": lambda thing, seconds, step=0.3: thing()}.items():
            self.patch(name, value)
        p = mock.patch.object(R.time, "sleep")
        p.start()
        self.addCleanup(p.stop)

    def sh(self, argv, timeout=60):
        self.assertEqual(argv[1], "send-keys")
        self.keys.append(argv[-1])
        self.assertLess(len(self.keys), 20, "it keeps hanging up")
        if argv[-1] == "h" and self.works:
            self.bar, self.microphone = "", False
        return 0, ""

    def test_an_unknown_call_bar_is_still_hung_up(self):
        R.remember(self.talk)
        self.assertTrue(R.hang_up_talk(self.talk))
        self.assertEqual((self.keys, self.microphone), (["C-x", "h"], False))

    def test_as_long_as_the_microphone_is_in_use_it_did_not_hang_up(self):
        self.works, back = False, []
        for name, value in {"possible_talks": lambda: [self.talk], "close_line": lambda: True, "done_speaking": lambda: None, "began": lambda now=False: 0, "devices_back": lambda kinds: back.append(kinds) or []}.items():
            self.patch(name, value)
        R.remember(self.talk)
        self.assertEqual(R.close_all(), ["Writer did not hang up. Look at that window"])
        self.assertEqual(back, [("output",)])           # the microphone of the Mac stays away from Claude
        self.assertEqual(R.last_on_line(), self.talk)   # so hanging up again tries again

    def test_right_after_a_call_it_waits_for_the_microphone_too(self):
        self.microphone, looked = False, []

        def wait_for(thing, seconds, step=0.3):
            if seconds == 5:
                looked.append(1)
                self.microphone = True
            return thing()
        for name, value in {"wait_for": wait_for, "possible_talks": lambda: [self.talk], "close_line": lambda: True, "done_speaking": lambda: None, "began": lambda now=False: time.time(), "devices_back": lambda kinds: []}.items():
            self.patch(name, value)
        R.remember(self.talk)
        self.assertEqual((R.close_all(), looked, self.keys), ([], [1], ["C-x", "h"]))

    def test_the_watcher_hangs_up_whoever_picks_up_late(self):
        """You hang up before Claude picks up, and it does so later, with an unknown bar. Hanging up again does not make it forget."""
        for again, late in ((None, 8), (29, 35), (None, 55)):
            with self.subTest((again, late)):
                self.late(again, late)

    def late(self, again, late):
        clock, self.microphone = [1000.0], False
        self.keys.clear()

        def sleep(seconds):
            clock[0] += seconds
            self.assertLess(clock[0], 1200, "it does not stop")
            self.microphone = 1000 + late <= clock[0] and not self.keys

        def wait_for(thing, seconds, step=0.3):
            end = clock[0] + seconds
            while not (seen := thing()) and clock[0] < end:
                sleep(step)
            return seen
        for name, value in {"wait_for": wait_for, "agents": lambda: [], "close_line": lambda: True, "done_speaking": lambda: None, "began": lambda now=False: 1000.0, "devices_back": lambda kinds: [], "line_pid": lambda: None, "phone_there": lambda: False}.items():
            self.patch(name, value)
        with mock.patch.object(R.time, "sleep", sleep), mock.patch.object(R.time, "time", lambda: clock[0]):
            R.remember(self.talk)
            self.assertEqual((R.close_all(), self.keys), ([], []))      # nobody there yet
            if again:
                clock[0] = 1000.0 + again
                self.assertEqual((R.close_all(), self.keys), ([], []))
            self.assertIsNone(R.last_on_line())                         # hung up
            self.assertEqual(R.possible_talks(), [self.talk])           # but not forgotten
            self.assertEqual(R.watch(), 0)
            self.assertEqual((self.keys, self.microphone, R.called()), (["C-x", "h"], False, []))

    def test_the_watcher_does_not_forget_a_call_that_starts_just_then(self):
        new, asked = R.Talk(R.agents()[1], "%2", 20, "t"), []

        def line_pid():
            asked.append(1)
            if len(asked) == 1:
                return None
            if len(asked) == 2:
                R.remember(new)
                return 5
            raise KeyboardInterrupt         # enough seen
        for name, value in {"line_pid": line_pid, "possible_talks": lambda: [], "listens": lambda t: False, "began": lambda now=False: 0, "phone_there": lambda: True}.items():
            self.patch(name, value)
        with self.assertRaises(KeyboardInterrupt):
            R.watch()
        self.assertEqual(R.last_on_line(), new)

    def test_the_watcher_does_not_forget_while_a_call_is_being_set_up(self):
        waited = []

        def sleep(seconds):
            waited.append(1)
            raise KeyboardInterrupt
        for name, value in {"line_pid": lambda: None, "possible_talks": lambda: [], "listens": lambda t: False, "began": lambda now=False: 0, "phone_there": lambda: False}.items():
            self.patch(name, value)
        R.remember(self.talk)
        with R.lock("call") as mine, mock.patch.object(R.time, "sleep", sleep), self.assertRaises(KeyboardInterrupt):
            self.assertTrue(mine)
            R.watch()
        self.assertEqual((R.last_on_line(), waited), (self.talk, [1]))

    def test_somebody_who_picks_up_late_does_not_stay_on_during_the_next_call(self):
        """The first one was hung up before it picked up. It does so while the second one is woken up."""
        self.microphone, order = False, []
        other = R.Talk(R.agents()[1], "%2", 20, "t")

        def wake(agent):
            self.microphone = True
            return other
        for name, value in {"agents": lambda: [], "listens": lambda t: t == self.talk and self.microphone, "talk_of": lambda agent: None, "wake": wake, "field_of": lambda t: "", "brief": lambda t, ids: None,
                            "devices_to_phone": lambda: order.append(self.microphone), "type_text": lambda t, text: order.append(t.pane), "stop_tone": lambda: None}.items():
            self.patch(name, value)
        R.remember(self.talk)
        R.remember()
        self.assertIsNone(R.current_call())
        with self.assertRaises(R.Refused):
            R.connect(other.agent)
        self.assertEqual((order, self.keys), ([False, "%2"], ["C-x", "h"]))

    def test_somebody_who_picks_up_during_the_next_call_is_hung_up_alone(self):
        second, clock, hung_up = R.Talk(R.agents()[1], "%2", 20, "t"), [1000.0], []

        def hang(talk):
            hung_up.append((talk.pane, clock[0]))
            return True

        def sleep(seconds):
            clock[0] += seconds
            if clock[0] > 1090:
                raise KeyboardInterrupt         # enough seen
        for bar in (False, True):               # with an unknown bar, and with the known one
            clock[0] = 1000.0
            hung_up.clear()
            on = lambda t: t == second or t == self.talk and clock[0] >= 1025 and not hung_up
            dictating = lambda t, bar=bar, on=on: on(t) and not bar or t == self.talk and clock[0] >= 1070      # after a minute it is your own business again
            for name, value in {"agents": lambda: [], "listens": dictating, "on_call": lambda t, state="", bar=bar, on=on: on(t) and (bar or t == second), "hang_up_talk": hang, "began": lambda now=False: 1020.0, "line_pid": lambda: 5, "phone_there": lambda: True}.items():
                self.patch(name, value)
            with self.subTest(bar), mock.patch.object(R.time, "sleep", sleep), mock.patch.object(R.time, "time", lambda: clock[0]):
                R.remember(self.talk)
                R.remember()
                clock[0] = 1020.0
                R.remember(second)
                with self.assertRaises(KeyboardInterrupt):
                    R.watch()
                self.assertEqual(hung_up, [("%1", 1026.0)])
                self.assertEqual(R.last_on_line(), second)

    def test_a_transfer_hangs_up_everybody_who_is_on(self):
        """The first one picked up late, during a call with the second one. Then you ask for the third one."""
        second, third = R.Talk(R.agents()[1], "%2", 20, "t"), R.Talk(R.agents()[0], "%3", 30, "u")
        on, order = {"%1", "%2"}, []

        def hang(talk):
            order.append(talk.pane)
            self.assertLess(len(order), 20, "it keeps hanging up")
            on.discard(talk.pane)
            return True
        for name, value in {"agents": lambda: [], "listens": lambda t: t.pane in on, "on_call": lambda t, state="": t == second and "%2" in on, "talk_of": lambda agent: third, "hang_up_talk": hang, "field_of": lambda t: "", "brief": lambda t, ids: None,
                            "ring": lambda after=0: None, "devices_to_phone": lambda: None, "type_text": lambda t, text: order.append(text), "stop_tone": lambda: None}.items():
            self.patch(name, value)
        R.remember(self.talk)
        R.remember(second)
        with self.assertRaises(R.Refused):
            R.connect(third.agent)
        self.assertEqual(order, ["%2", "%1", "/voice call"])

    def test_after_a_longer_call_it_forgets_who_was_on_the_line(self):
        for name, value in {"possible_talks": lambda: [self.talk], "close_line": lambda: True, "done_speaking": lambda: None, "began": lambda now=False: 0, "devices_back": lambda kinds: []}.items():
            self.patch(name, value)
        with mock.patch.object(R.time, "time", lambda now=time.time() - 61: now):
            R.remember(self.talk)
        self.assertEqual((R.close_all(), R.called()), ([], []))

    def transfer(self):
        """The first agent is on the line with a call bar this program does not know. Now it calls the second one."""
        other = R.Talk(R.agents()[1], "%2", 20, "t")
        self.typed = []
        self.keys.clear()
        for name, value in {"possible_talks": lambda: [self.talk, other], "listens": lambda t: t == self.talk and self.microphone, "talk_of": lambda agent: other, "field_of": lambda t: "", "device": lambda kind, name=None: True,
                            "ring": lambda after=0: None, "brief": lambda t, ids: None, "devices_to_phone": lambda: None, "type_text": lambda t, text: self.typed.append((t.pane, text, self.microphone)), "stop_tone": lambda: None}.items():
            self.patch(name, value)
        R.remember(self.talk)
        with self.assertRaises(R.Refused) as e:         # nobody picks up here, because the bar stays unknown
            R.connect(other.agent)
        return str(e.exception), other

    def test_a_transfer_hangs_up_a_call_with_an_unknown_bar_first(self):
        for after in ("", "Voice Call · listening"):        # the second one is just as unknown, so the app never says it is connected
            self.microphone = True
            self.patch("bottom_lines", lambda t, after=after: "" if self.microphone else after)
            with self.subTest(after):
                reason, other = self.transfer()
                self.assertEqual((self.keys, self.typed), (["C-x", "h"], [("%2", "/voice call", False)]))
                self.assertEqual(reason, f"{other.agent.name} did not pick up")

    def test_no_transfer_while_the_first_one_still_listens(self):
        self.works = False
        reason, _ = self.transfer()
        self.assertEqual((reason, self.typed), ("Writer did not hang up", []))
        self.assertEqual(R.current_call(), self.talk)       # so the watcher and the app still see it

    def test_the_same_bar_tells_who_picked_up_and_who_is_on_the_line(self):
        for bar, there in (("  ✔ Call · listening · ctrl+x h", True), ("✔ Call · speaking", True), ("  ✔ Call · connecting", False), ("Voice Call · listening", False), ("      ✔ Call · listening", False), ("? help · ✔ Call · listening", False)):
            self.bar = bar
            with self.subTest(bar):
                self.assertEqual(R.on_call(self.talk, "(listening|speaking)"), there)
        self.bar = "  ✔ Call · connecting"
        self.assertTrue(R.on_call(self.talk))

    def test_dictating_in_another_session_is_not_a_call(self):
        self.assertTrue(R.hang_up_talk(self.talk))
        self.assertEqual(self.keys, [])


class Microphone(Base):
    def test_only_a_program_of_this_session_counts(self):
        talk = R.Talk(R.agents()[0], "%1", 10, "s")
        self.patch("sh", lambda argv, timeout=60: (0, "   10     1\n   20    10\n   30    20\n   40     1\n"))
        for users, expected in ((set(), False), ({10}, True), ({30}, True), ({40}, False), ({99}, False), ({40, 20}, True)):
            self.patch("microphone_users", lambda users=users: users)
            with self.subTest(users):
                self.assertEqual(R.listens(talk), expected)

    def test_an_unreadable_process_list_counts_as_in_use(self):
        self.patch("sh", lambda argv, timeout=60: (124, ""))
        for users, expected in ((set(), False), ({40}, True)):
            self.patch("microphone_users", lambda users=users: users)
            self.assertEqual(R.listens(R.Talk(R.agents()[0], "%1", 10, "s")), expected)

    def test_a_loop_in_the_process_list_ends(self):
        self.patch("sh", lambda argv, timeout=60: (0, "   30    40\n   40    30\n"))
        self.patch("microphone_users", lambda: {30})
        self.assertFalse(R.listens(R.Talk(R.agents()[0], "%1", 10, "s")))

    def test_only_input_counts(self):
        facts = {(1, "prs#"): [5, 6, 7], (5, "piri"): [1], (6, "piri"): [0], (6, "piro"): [1], (6, "pir?"): [1], (5, "ppid"): [50], (6, "ppid"): [60], (7, "ppid"): [70]}
        self.patch("core_audio", lambda thing, selector, kind: facts.get((thing, selector)))
        self.assertEqual(R.microphone_users(), {50})

    def test_without_an_answer_of_macos_it_is_unclear(self):
        talk = R.Talk(R.agents()[0], "%1", 10, "s")
        for name, value in {"core_audio": lambda *a: None, "alive": lambda pid: True, "field_of": lambda t: "", "bottom_lines": lambda t: "", "status_of": lambda pid: "waiting"}.items():
            self.patch(name, value)
        self.assertEqual((R.listens(talk), R.unclear(talk)), (False, True))
        R.remember(talk)
        self.assertFalse(R.hang_up_talk(talk))

    @unittest.skipUnless(sys.platform == "darwin", "CoreAudio is on a Mac only")
    def test_macos_can_be_asked(self):
        self.assertIsNone(R.core_audio(1, "none", R.ctypes.c_uint32))
        self.assertIsInstance(R.microphone_users(), set)


class Calling(Base):
    """The order of a call, with stand-ins for the screen, the devices and the line."""

    def setUp(self):
        super().setUp()
        self.steps, self.on, self.devices = [], None, {"input": "Mic", "output": "Speakers"}
        self.talks = {a.id: R.Talk(a, f"%{n}", 50 + n, "s") for n, a in enumerate(R.agents())}
        self.picks_up, self.there = True, {"input": ["RingpaneMic ", "Mic"], "output": ["BlackHole 2ch", "RingpaneMic Mirror", "Speakers"]}
        note = self.steps.append
        for name, value in {
                "talk_of": lambda a: self.talks.get(a.id), "current_call": lambda: self.on, "possible_talks": lambda: [self.on] if self.on else [], "alive": lambda pid: True,
                "field_of": lambda t: "", "unclear": lambda t: False, "brief": lambda t, ids: note(f"brief {t.agent.id}"), "announce": lambda what, name="": note(what), "ring": lambda after=0: note(f"ring {after}"),
                "stop_tone": lambda: note("silence"), "phone_there": lambda: True, "hang_up_talk": self.hang, "type_text": self.type, "device": self.device, "close_line": lambda: note("line closed") or True,
                "all_devices": lambda kind: self.there[kind], "quiet": lambda *a, **k: None, "wait_for": lambda thing, seconds, step=0.3: thing(), "bottom_lines": lambda t: "  ✔ Call · listening · ctrl+x h to hang up" if self.on == t else "", "done_speaking": lambda: None}.items():
            self.patch(name, value)

    def device(self, kind, name=None):
        if name is None:
            return self.devices[kind]
        self.devices[kind] = name
        return True

    def type(self, talk, text):
        self.steps.append(text)
        if self.picks_up:
            self.on = talk

    def hang(self, talk):
        self.steps.append(f"hang up {talk.agent.id}")
        self.on = None
        return True

    def call(self, id_):
        self.steps.clear()
        return R.call(R.find_agent(id_), lambda: None)

    def test_a_first_call(self):
        self.assertEqual(self.call("writer"), ("", "connected to Writer", True))
        self.assertEqual(self.steps, ["brief writer", "/voice call", "silence", "connected", "silence"])
        self.assertEqual(self.devices, {"input": "RingpaneMic ", "output": "BlackHole 2ch"})
        self.assertIsNone(R.ringing())

    def test_a_transfer_keeps_the_first_one_until_the_second_is_ready(self):
        self.call("writer")
        self.assertEqual(self.call("planner")[0], "")
        self.assertEqual(self.steps[:5], ["ring 0", "brief planner", "hang up writer", "/voice call", "silence"])

    def test_a_sleeping_agent_is_announced_before_it_rings(self):
        self.call("writer")
        planner = self.talks.pop("planner")
        self.patch("wake", lambda a: self.steps.append("start") or planner)
        self.assertEqual(self.call("planner")[0], "")
        self.assertEqual(self.steps[:5], ["wake", "ring 4", "start", "brief planner", "hang up writer"])

    def test_who_rings_is_visible_during_a_transfer(self):
        self.call("writer")
        seen = []
        self.patch("ring", lambda after=0: seen.append(R.ringing()))
        self.call("planner")
        self.assertEqual((seen, R.ringing()), (["planner"], None))

    def test_a_failed_first_call_closes_everything(self):
        self.picks_up = False
        reason, _, closed = self.call("writer")
        self.assertEqual((reason, closed), ("Writer did not pick up", True))
        self.assertIn("line closed", self.steps)
        self.assertEqual(self.devices, {"input": "Mic", "output": "Speakers"})

    def test_a_failed_transfer_keeps_the_running_call(self):
        self.call("writer")
        self.patch("field_of", lambda t: "half a sentence" if t.agent.id == "planner" else "")
        reason, _, closed = self.call("planner")
        self.assertIn("still text", reason)
        self.assertTrue(closed)
        self.assertEqual(self.on.agent.id, "writer")
        self.assertNotIn("line closed", self.steps)

    def test_only_one_call_is_set_up_at_a_time(self):
        with R.lock("call") as mine:
            self.assertTrue(mine)
            self.assertIn("another call", self.call("writer")[0])

    def test_your_own_change_of_devices_stays(self):
        self.call("writer")
        self.devices["output"] = "Headphones"
        self.assertEqual(R.close_all(), [])
        self.assertEqual(self.devices, {"input": "Mic", "output": "Headphones"})

    def test_a_device_that_is_gone_does_not_block_hanging_up(self):
        self.devices["output"] = "Earbuds"          # not on the list any more when the call ends
        self.call("writer")
        self.assertEqual(R.close_all(), [])
        self.assertEqual(self.devices, {"input": "Mic", "output": "Speakers"})
        self.assertFalse((R.STATE / "devices.json").exists())

    def test_which_device_replaces_one_that_is_gone(self):
        self.devices["output"] = "Earbuds"
        for there, now, left in ((["BlackHole 2ch", "BlackHole 16ch", "Screen", "Mac mini Speakers"], "Mac mini Speakers", False), (["BlackHole 2ch", "Screen"], "Screen", False),
                                 (["BlackHole 2ch"], "BlackHole 2ch", False), ([], "BlackHole 2ch", True)):
            with self.subTest(there):
                R.write_json(R.STATE / "devices.json", {"input": "Mic", "output": "Earbuds"})
                self.devices, self.there["output"] = {"input": "Mic", "output": "BlackHole 2ch"}, there
                R.devices_back(("input", "output"))
                self.assertEqual((self.devices["output"], (R.STATE / "devices.json").exists()), (now, left))

    def test_a_typing_error_during_a_call_does_not_stop_the_hanging_up(self):
        self.call("writer")
        R.write_json(R.STATE / "settings.json", R.config())         # what opening the line does
        (R.CONFIG / "config.json").write_text("{,}", encoding="utf-8")
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(R.cmd_call("planner", "d"), 1)
        self.assertIn("ERROR: ", out.getvalue())
        self.assertIn("not valid JSON", out.getvalue())
        self.assertRaises(R.Refused, R.cmd_connect, "planner")
        self.assertEqual(self.on.agent.id, "writer")
        self.assertEqual(R.close_all(), [])
        self.assertIsNone(self.on)
        self.assertEqual(self.devices, {"input": "Mic", "output": "Speakers"})
        self.assertRaises(R.Refused, R.config)

    def test_no_line_for_an_iphone_that_was_unpaired_meanwhile(self):
        opened = []
        self.patch("open_line", lambda: opened.append(1) or {"ip": "100.64.0.1", "port": 10991, "key": "k"})
        for paired, code in (("d", 0), ("another", 1), (None, 1)):
            R.write_json(R.CONFIG / "device.json", {"id": paired}) if paired else (R.CONFIG / "device.json").unlink()
            with contextlib.redirect_stdout(io.StringIO()) as out:
                self.assertEqual(R.cmd_call("writer", "d"), code)
            self.assertEqual("not paired any more" in out.getvalue(), bool(code))
            self.assertEqual(R.close_all(), [])
        self.assertEqual(opened, [1])

    def test_an_old_call_does_not_end_the_call_of_the_new_iphone(self):
        self.call("writer")
        R.write_json(R.CONFIG / "device.json", {"id": "new"})
        closed = []
        self.patch("close_all", lambda: closed.append(1) or [])
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(R.cmd_call("writer", "old"), 1)
        self.assertEqual((self.on.agent.id, closed), ("writer", []))

    def test_closing_with_broken_settings_and_no_line_puts_the_devices_back(self):
        R.write_json(R.STATE / "devices.json", {"input": "Mic", "output": "Speakers"})
        self.devices = R.phone_devices()
        (R.CONFIG / "config.json").write_text("{")
        self.assertEqual(R.devices_back(tuple(self.devices)), [])
        self.assertEqual(self.devices, {"input": "Mic", "output": "Speakers"})

    def test_a_home_folder_that_does_not_exist(self):
        self.settings(claude_dirs=["~nobody-here/x"])
        self.assertEqual((list(R.session_files()), R.status_of(1)), ([], None))

    def test_other_devices_in_the_settings_count_from_the_next_call(self):
        self.call("writer")
        R.write_json(R.STATE / "settings.json", R.config())
        self.settings(claude_output="Another 2ch", line_app="~/Elsewhere/RingpaneLine.app")
        self.assertEqual(R.line_app().name, "RingpaneLine.app")
        self.assertNotIn("Elsewhere", str(R.line_app()))
        self.assertEqual(R.close_all(), [])
        self.assertEqual(self.devices, {"input": "Mic", "output": "Speakers"})
        self.assertIn("Elsewhere", str(R.line_app()))

    def test_a_device_that_does_not_go_back_is_a_note(self):
        self.call("writer")
        self.patch("device", lambda kind, name=None: self.devices[kind] if name is None else False)
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(R.close_all(), [])
        self.assertIn("still set to the phone", err.getvalue())
        self.assertIn("still set to the phone", (R.STATE / "log.ndjson").read_text(encoding="utf-8"))

    def test_unpairing_ends_the_call(self):
        self.call("writer")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(R.cmd_unpair(), 0)
        self.assertIsNone(self.on)
        self.assertIn("line closed", self.steps)

    def test_an_agent_cannot_call_you(self):
        self.patch("line_pid", lambda: None)
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(R.cmd_connect("writer"), 1)
        self.assertIn("no open line", err.getvalue())


class FakeMac:
    def __init__(self):
        self.turn, self.runs, self.logged, self.answers = 0, [], [], {}
        self.on, self.rings = None, None

    def book(self):
        return [("writer", "Writer", "idle", 1799999000), ("planner", "Planner", "asleep", None)]

    def ids(self):
        return ["writer", "planner"]

    def current(self):
        return self.on

    def ringing(self):
        return self.rings

    def line(self):
        return {"ip": "100.64.0.1", "port": 10991, "key": "k"} if self.on else None

    def seconds(self):
        return 150

    def run(self, args, seconds, turn=None):
        self.runs.append(args)
        return self.answers.get(args[0], (0, 'line:{"ip": "100.64.0.1", "port": 10991, "key": "k"}'))

    def log(self, **fields):
        self.logged.append(fields)


class ServiceTests(Base):
    def setUp(self):
        super().setUp()
        self.time, self.count = 1_800_000_000, 0
        self.vault, self.mac = R.Vault(), FakeMac()
        self.code = self.vault.new_code(minutes=10 ** 9)
        self.service = R.Service(self.mac, self.vault, clock=lambda: self.time)
        self.key, self.device = R.key_from(self.code), "pair"
        self.device = self.ask("POST", "/pair", {"name": "iPhone"})[1]["device"]

    def ask(self, method, path, fields=None, key=None, at=None, nonce=None, spoil=None):
        self.count += 1
        body = json.dumps(fields).encode() if fields is not None else b""
        key, at, nonce = key or self.key, str(self.time if at is None else at), nonce or f"{self.count:032x}"
        headers = {"X-Device": self.device, "X-Time": at, "X-Nonce": nonce, "X-Signature": R.sign(key, method, path, at, nonce, R.digest(body))}
        status, out, text = self.service.answer(method, path, headers, spoil or body)
        if out:
            self.assertEqual(out["X-Signature"], R.sign(self.key, "answer", nonce, status, R.digest(text)))
        answer = json.loads(text)
        self.assertEqual(answer.pop("contract"), "ringpane/1")
        return status, answer, bool(out)

    def test_the_same_sum_as_the_app(self):
        """These two values are in PhoneCoreTests.swift too."""
        self.assertEqual(R.sign("00" * 32, "POST", "/call", "1800000000", "ab" * 16, R.digest(b'{"agent":"writer"}')), "3e411f0cb0ca368888a78ada36a2179fd7822cd3ec0e151f5a97c58180a71cb3")
        self.assertEqual(R.key_from("abcd efgh jkmn pqrs"), "54d67fc8b25b771e51d545b6fdec397fffde0a820e051c231b0733181a9ddd98")

    def test_the_phone_book(self):
        self.mac.on, self.mac.rings = "writer", "planner"
        status, book, signed = self.ask("GET", "/agents")
        self.assertEqual((status, signed), (200, True))
        self.assertEqual(book, {"agents": [{"id": "writer", "name": "Writer", "state": "idle", "since": 1799999000}, {"id": "planner", "name": "Planner", "state": "asleep", "since": None}],
                                "call": "writer", "ringing": "planner", "on_line": True, "measured": 1_800_000_000})

    def test_somebody_who_left_the_phone_book_is_still_on_the_line(self):
        self.mac.on = "gone"
        book = self.ask("GET", "/agents")[1]
        self.assertEqual((book["call"], book["on_line"]), (None, True))

    def test_a_stranger_gets_nothing(self):
        for wrong in ({"key": "11" * 32}, {"nonce": "x"}, {"spoil": b'{"agent": "planner"}'}):
            with self.subTest(wrong):
                self.assertEqual(self.ask("POST", "/call", {"agent": "writer"}, **wrong), (401, {"error": "this device is not paired"}, False))
        self.device = "somebody"
        self.assertEqual(self.ask("GET", "/agents")[0], 401)
        self.assertEqual(self.mac.runs, [])

    def test_a_request_counts_once_and_only_now(self):
        self.assertEqual(self.ask("POST", "/call", {"agent": "writer"}, nonce="ab" * 16)[0], 200)
        self.assertEqual(self.ask("POST", "/call", {"agent": "writer"}, nonce="ab" * 16)[0], 401)
        for at in (self.time - 61, self.time + 61):
            self.assertEqual(self.ask("POST", "/call", {"agent": "writer"}, at=at)[0], 401)
        again = R.Service(self.mac, self.vault, clock=lambda: self.time)        # also after a restart
        self.service = again
        self.assertEqual(self.ask("POST", "/call", {"agent": "writer"}, nonce="ab" * 16)[0], 401)
        self.assertEqual(self.mac.runs, [["_call", "writer", self.device]])

    def test_a_code_works_once_and_not_too_late(self):
        self.device = "pair"
        self.assertEqual(self.ask("POST", "/pair", {"name": "Second"})[0], 401)
        self.key = R.key_from(self.vault.new_code(minutes=-1))
        self.assertEqual(self.ask("POST", "/pair", {"name": "Late"})[0], 401)
        self.assertEqual(self.vault.read("device")["name"], "iPhone")

    def test_another_iphone_ends_the_call_of_the_first(self):
        self.assertEqual(self.mac.runs, [])         # there was no other iPhone before the first one
        for runs in (1, 2):
            self.device, self.key = "pair", R.key_from(self.vault.new_code())
            self.vault.write("pairing", {**self.vault.read("pairing"), "until": 10 ** 11})
            self.assertEqual(self.ask("POST", "/pair", {"name": "Second"})[0], 200)
            R.wait_for(lambda n=runs: len(self.mac.runs) >= n, 2, 0.01)
            self.assertEqual(self.mac.runs, [["hangup"]] * runs)

    def test_the_new_iphone_waits_until_the_old_call_is_closed(self):
        order, go, run = [], threading.Event(), self.mac.run

        def slow(args, seconds, turn=None):
            if args == ["hangup"]:
                go.wait(5)
            order.append(args[0])
            return run(args, seconds, turn)
        code = self.vault.new_code()
        self.vault.write("pairing", {**self.vault.read("pairing"), "until": 10 ** 11})
        self.mac.on = "writer"
        with mock.patch.object(self.mac, "run", slow):
            self.device, self.key = "pair", R.key_from(code)
            self.device = self.ask("POST", "/pair", {"name": "Second"})[1]["device"]
            with mock.patch.object(self.service, "after_cleaning", lambda s, wait=self.service.after_cleaning: wait(0.01)):
                self.assertEqual((self.ask("POST", "/call", {"agent": "writer"})[0], self.ask("POST", "/line")[0], order), (409, 409, []))
            caller = threading.Thread(target=self.ask, args=("POST", "/call", {"agent": "writer"}))
            caller.start()
            go.set()
            caller.join(5)
        self.assertEqual(order, ["hangup", "_call"])

    def test_a_second_service_says_so(self):
        with R.Server(("127.0.0.1", 0), R.door(self.service)) as first:
            self.settings(http_port=first.server_address[1])
            with self.assertRaisesRegex(R.Refused, "already running"):
                R.cmd_serve()

    def test_unpaired_means_out(self):
        self.vault.unpair()
        self.assertEqual(self.ask("GET", "/agents")[0], 401)

    def test_secrets_are_only_readable_for_you(self):
        for f in R.CONFIG.glob("*.json"):
            self.assertEqual(f.stat().st_mode & 0o077, 0, f.name)
        os.chmod(R.CONFIG / "device.json", 0o644)
        self.assertEqual(self.ask("GET", "/agents")[0], 503)

    def test_calling(self):
        self.assertEqual(self.ask("POST", "/call", {"agent": "writer"})[1], {"result": "ok", "line": {"ip": "100.64.0.1", "port": 10991, "key": "k"}})
        self.assertEqual(self.ask("POST", "/call", {"agent": "stranger"})[0], 403)
        self.assertEqual(self.ask("POST", "/call", {"agent": ["writer"]})[0], 403)
        self.mac.answers["_call"] = (1, "ERROR: there is still text")
        self.assertEqual(self.ask("POST", "/call", {"agent": "writer"})[1], {"result": "refused", "reason": "there is still text"})
        self.mac.answers["_call"] = (2, "ERROR: the line did not close")        # then the app keeps its button
        self.assertEqual(self.ask("POST", "/call", {"agent": "writer"})[0], 504)
        self.assertNotIn("k", json.dumps([v for f in self.mac.logged for v in f.values() if v == "k"]))

    def test_hanging_up_overtakes_an_older_call(self):
        self.time += 5
        self.assertEqual(self.ask("POST", "/hangup", {})[1], {"result": "ok"})
        self.assertEqual(self.ask("POST", "/call", {"agent": "writer"}, at=self.time - 3)[0], 409)
        self.assertEqual(self.mac.runs, [["hangup"]])
        self.mac.on = "writer"
        self.assertEqual(self.ask("POST", "/line", {}, at=self.time - 3)[0], 409)

    def test_hanging_up_that_is_not_certain(self):
        self.mac.answers["hangup"] = (1, "ERROR: Writer did not hang up")
        self.assertEqual(self.ask("POST", "/hangup", {})[1]["result"], "partial")

    def test_the_line_of_a_running_call(self):
        self.assertEqual(self.ask("POST", "/line", {})[0], 409)
        self.mac.on = "writer"
        self.assertEqual(self.ask("POST", "/line", {})[1]["line"]["port"], 10991)

    def test_an_error_never_shows_its_inside(self):
        self.mac.book = mock.Mock(side_effect=RuntimeError("/Users/me/secret"))
        self.assertEqual(self.ask("GET", "/agents"), (500, {"error": "something went wrong on the Mac"}, True))

    def test_unknown_requests(self):
        self.assertEqual(self.ask("GET", "/")[0], 404)
        self.assertEqual(self.ask("POST", "/call", ["writer"])[0], 400)

    def test_over_http(self):
        server = R.Server(("127.0.0.1", 0), R.door(self.service))
        self.addCleanup(server.server_close)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)

        def ask(method, path, headers=None, body=None):
            c = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=5)
            with contextlib.closing(c):
                c.request(method, path, body=body, headers=headers or {})
                r = c.getresponse()
                return r.status, r.read()
        self.assertEqual(ask("GET", "/agents")[0], 401)
        self.assertEqual(ask("POST", "/call", body=b"x" * 5000), (413, b""))
        nonce = "cd" * 16
        good = {"X-Device": self.device, "X-Time": str(self.time), "X-Nonce": nonce, "X-Signature": R.sign(self.key, "GET", "/agents", str(self.time), nonce, R.digest(b""))}
        status, text = ask("GET", "/agents", good)
        self.assertEqual((status, len(json.loads(text)["agents"])), (200, 2))


if __name__ == "__main__":
    unittest.main()
