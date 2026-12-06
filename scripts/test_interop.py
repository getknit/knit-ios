"""Tests for interop.py's pure parts: the parsers that read a resumed photo's lines on Android and the iPhone, the checks
built on them, and the noise picture's size. Run anywhere with `python3 -m unittest discover -s scripts -p 'test_*.py'`,
as `scripts/check.sh scripts` does: nothing here touches a phone, an adapter or adb, and the picture's test skips
without Pillow."""

from __future__ import annotations

import argparse
import ast
import base64
import collections
import contextlib
import hashlib
import importlib.util
import io
import json
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import interop  # noqa: E402

# A photo's blob, the iPhone and an Android phone, shaped as the lines print them: 64 lowercase hex characters, and
# node ids of 26 base32 characters.
HASH = "82c382d1" + "3f" * 28
H12 = HASH[:12]
IPHONE = "dlrr2hznq7xk4mbvw3cfeta5ue"
PHONE = "24sd5jd4ojw6rkhnm2qyx7vb3a"


class AndroidReceiveLinesTest(unittest.TestCase):
    def test_a_whole_start_declares_the_whole(self) -> None:
        rx = interop.parse_android_rx(f"rx ATTACHMENT/{HASH} 701744B ← {IPHONE}")
        self.assertEqual(
            rx and (rx["phase"], rx["kind"], rx["hash"], rx["bytes"], rx["peer"], rx["offset"]), ("start", "ATTACHMENT", HASH, 701744, IPHONE, 0)
        )

    def test_a_start_without_a_size_reads_as_none(self) -> None:
        rx = interop.parse_android_rx(f"rx ATTACHMENT/{HASH} ?B ← {IPHONE}")
        self.assertEqual(rx and (rx["phase"], rx["bytes"], rx["offset"]), ("start", None, 0))

    def test_a_resumed_start_declares_the_tail_and_its_offset(self) -> None:
        rx = interop.parse_android_rx(f"rx ATTACHMENT/{HASH} 668948B ← {IPHONE} from 32768")
        self.assertEqual(rx and (rx["phase"], rx["bytes"], rx["peer"], rx["offset"]), ("start", 668948, IPHONE, 32768))

    def test_a_whole_end(self) -> None:
        rx = interop.parse_android_rx(f"rx ATTACHMENT/{HASH} 701744B in 23335ms ← {IPHONE}")
        self.assertEqual(rx and (rx["phase"], rx["bytes"], rx["ms"], rx["peer"], rx["offset"]), ("end", 701744, 23335, IPHONE, 0))

    def test_a_resumed_end_counts_the_tail_on_air(self) -> None:
        rx = interop.parse_android_rx(f"rx ATTACHMENT/{HASH} 668948B in 60012ms ← {IPHONE} from 32768")
        self.assertEqual(rx and (rx["phase"], rx["bytes"], rx["ms"], rx["peer"], rx["offset"]), ("end", 668948, 60012, IPHONE, 32768))

    def test_a_refused_resume_keeps_its_reason(self) -> None:
        rx = interop.parse_android_rx(f"rx ATTACHMENT/{HASH} refused ← {IPHONE} from 32768: resumed 1200ms ago")
        self.assertEqual(rx and (rx["phase"], rx["offset"], rx["reason"], rx["bytes"]), ("refused", 32768, "resumed 1200ms ago", None))

    def test_an_avatar_keeps_its_kind(self) -> None:
        rx = interop.parse_android_rx(f"rx AVATAR/{HASH} 41000B in 900ms ← {IPHONE}")
        self.assertEqual(rx and rx["kind"], "AVATAR")

    def test_other_lines_are_none(self) -> None:
        for line in (
            f"bt link up: {IPHONE} (client)",
            f"file ATTACHMENT/{HASH} 668948B in 23335ms @28672 → {IPHONE}",
            f"rx ATTACHMENT/{H12} 701744B ← {IPHONE}",
            f"rx ATTACHMENT/<bad key> 701744B ← {IPHONE}",
        ):
            self.assertIsNone(interop.parse_android_rx(line), line)


class AndroidHolderLinesTest(unittest.TestCase):
    def test_a_whole_serve(self) -> None:
        sent = interop.parse_android_file_sent(f"file ATTACHMENT/{HASH} 701744B in 23335ms @28672 → {IPHONE}")
        self.assertEqual(
            sent and (sent["hash"], sent["bytes"], sent["ms"], sent["rate"], sent["node"], sent["offset"], sent["windowed"]),
            (HASH, 701744, 23335, 28672, IPHONE, 0, False),
        )

    def test_a_resumed_serve_names_its_offset(self) -> None:
        sent = interop.parse_android_file_sent(f"file ATTACHMENT/{HASH} 668948B in 23335ms @28672 → {IPHONE} from 32768")
        self.assertEqual(sent and (sent["bytes"], sent["offset"], sent["windowed"]), (668948, 32768, False))

    def test_a_windowed_feed_says_so_after_the_offset(self) -> None:
        sent = interop.parse_android_file_sent(f"file ATTACHMENT/{HASH} 668948B in 23335ms @31000 → {IPHONE} from 32768 window")
        self.assertEqual(sent and (sent["rate"], sent["offset"], sent["windowed"]), (31000, 32768, True))
        whole = interop.parse_android_file_sent(f"file ATTACHMENT/{HASH} 701744B in 23335ms @0 → {IPHONE} window")
        self.assertEqual(whole and (whole["rate"], whole["offset"], whole["windowed"]), (0, 0, True))

    def test_a_receive_line_is_none(self) -> None:
        self.assertIsNone(interop.parse_android_file_sent(f"rx ATTACHMENT/{HASH} 701744B in 23335ms ← {IPHONE}"))


class KeptPrefixLinesTest(unittest.TestCase):
    def test_both_stores_keep_in_the_same_words(self) -> None:
        android = interop.parse_partial(f"partial {H12} kept 32768B")
        iphone = interop.parse_partial(f"mesh partial {H12} kept 32768B")
        self.assertEqual(android, {"hash": H12, "event": "kept", "bytes": 32768})
        self.assertEqual(iphone, android)

    def test_the_other_events(self) -> None:
        for words, event in (("dropped", "dropped"), ("evicted", "evicted"), ("stale, not kept", "stale")):
            line = interop.parse_partial(f"partial {H12} {words}")
            self.assertEqual(line, {"hash": H12, "event": event, "bytes": None}, words)

    def test_a_hash_of_another_width_is_none(self) -> None:
        self.assertIsNone(interop.parse_partial(f"partial {HASH} kept 32768B"))
        self.assertIsNone(interop.parse_partial(f"partial {H12[:8]} kept 32768B"))

    def test_the_last_kept_line_of_the_photo_wins(self) -> None:
        other = "ab" * 32
        messages = [f"partial {H12} kept 16384B", f"partial {other[:12]} kept 99999B", f"mesh partial {H12} kept 32768B", "bt state"]
        self.assertEqual(interop._kept_in(messages, HASH), 32768)
        self.assertIsNone(interop._kept_in(messages[3:], HASH))


class IPhoneFileLinesTest(unittest.TestCase):
    def test_a_resumed_arrival_names_the_tail_and_its_offset(self) -> None:
        line = interop.parse_ios_file(f"link file ATTACHMENT {H12} from {PHONE}: 668948 bytes resumed at 32768")
        self.assertEqual(line and (line["direction"], line["hash"], line["peer"], line["bytes"], line["offset"]), ("in", H12, PHONE, 668948, 32768))

    def test_a_whole_arrival(self) -> None:
        line = interop.parse_ios_file(f"link file ATTACHMENT {H12} from {PHONE}: 701744 bytes")
        self.assertEqual(line and (line["direction"], line["bytes"], line["offset"]), ("in", 701744, 0))

    def test_a_resumed_windowed_send(self) -> None:
        line = interop.parse_ios_file(f"link file ATTACHMENT {H12} to {PHONE}: 668948 bytes in 23335 ms @28672 window resumed at 32768")
        self.assertEqual(
            line and (line["direction"], line["peer"], line["bytes"], line["ms"], line["rate"], line["windowed"], line["offset"]),
            ("out", PHONE, 668948, 23335, 28672, True, 32768),
        )

    def test_a_send_at_a_pace_or_at_no_rate(self) -> None:
        paced = interop.parse_ios_file(f"link file ATTACHMENT {H12} to {PHONE}: 701744 bytes in 23335 ms @20000")
        self.assertEqual(paced and (paced["rate"], paced["windowed"], paced["offset"]), (20000, False, 0))
        bare = interop.parse_ios_file(f"link file ATTACHMENT {H12} to {PHONE}: 668948 bytes in 23335 ms resumed at 32768")
        self.assertEqual(bare and (bare["rate"], bare["windowed"], bare["offset"]), (None, False, 32768))

    def test_the_intakes_own_lines_are_none(self) -> None:
        for line in (
            f"link 7 file {H12} resumed at 32768",
            f"link 7 file {H12} refused resumed at 32768: resumed 1200ms ago",
            f"mesh partial {H12} kept 32768B",
        ):
            self.assertIsNone(interop.parse_ios_file(line), line)

    def test_lines_are_picked_by_direction_hash_and_peer(self) -> None:
        messages = [
            f"link file ATTACHMENT {H12} to {PHONE}: 701744 bytes in 20000 ms @28672",
            f"link file ATTACHMENT {H12} to {IPHONE}: 701744 bytes in 20000 ms @28672",
            f"link file ATTACHMENT {'ab' * 6} to {PHONE}: 1 bytes in 1 ms",
            f"link file ATTACHMENT {H12} to {PHONE}: 668948 bytes in 23335 ms @28672 resumed at 32768",
            f"link file ATTACHMENT {H12} from {PHONE}: 701744 bytes",
        ]
        picked = interop._ios_file_lines(messages, "out", HASH, PHONE)
        self.assertEqual([line["offset"] for line in picked], [0, 32768])


class SizesTest(unittest.TestCase):
    def test_the_prefix_and_the_tail_make_the_whole(self) -> None:
        self.assertEqual(interop._sizes_add_up(32768, 668948, 701716, "a test")["whole"], 701716)

    def test_a_mismatch_fails(self) -> None:
        with self.assertRaises(RuntimeError):
            interop._sizes_add_up(32768, 668948, 701744, "a test")

    def test_no_whole_passes_with_a_note(self) -> None:
        self.assertIn("note", interop._sizes_add_up(32768, 668948, None, "a test"))


class FakePhone:
    """Answers `logcat -d` with the lines given, as `adb shell` prints them in logcat's threadtime form."""

    def __init__(self, messages: list[str]) -> None:
        self.serial = "fake"
        self.messages = messages

    def shell(self, command: str, timeout: float = 30) -> str:
        tag = command.split("-s ", 1)[1].split(":", 1)[0]
        lines = ["--------- beginning of main"]
        lines += [f"10-25 14:03:07.123  4321  4400 D {tag}: {message}" for message in self.messages]
        return "\n".join(lines) + "\n"


class WholeFileChecksTest(unittest.TestCase):
    def test_a_whole_end_line_passes(self) -> None:
        phone = FakePhone([f"rx ATTACHMENT/{HASH} 701744B ← {IPHONE}", f"rx ATTACHMENT/{HASH} 701744B in 23335ms ← {IPHONE}"])
        self.assertEqual(interop._phone_got_file(phone, HASH, IPHONE), {"kind": "ATTACHMENT", "bytes": 701744, "ms": 23335})

    def test_a_resumed_end_line_is_resumed_not_whole(self) -> None:
        phone = FakePhone([f"rx ATTACHMENT/{HASH} 668948B in 60012ms ← {IPHONE} from 32768"])
        with self.assertRaisesRegex(RuntimeError, "resumed, not whole"):
            interop._phone_got_file(phone, HASH, IPHONE)

    def test_another_senders_line_is_not_the_one(self) -> None:
        phone = FakePhone([f"rx ATTACHMENT/{HASH} 701744B in 23335ms ← {PHONE}"])
        self.assertIsNone(interop._phone_got_file(phone, HASH, IPHONE))

    def test_resumed_counts_are_read_against_the_start(self) -> None:
        before = {"sent": 1, "resumedOut": 0, "resumedIn": 2}
        self.assertEqual(interop._resumed_since({"sent": 3, "resumedOut": 1, "resumedIn": 2}, before, "resumedOut"), 1)
        self.assertEqual(interop._resumed_since({"sent": 3}, {}, "resumedIn"), 0)


FAR = "kdlj2wquj6kcfzo6ykciiyuviy"
GROUP = "g-cb9d8ca1db033848ec74d40f"


class FakeNode:
    """Answers a node's `custody`, `groups` and `ratchet` control commands with one carried frame, one group and a
    `groupSeedsSent` count, as `ControlLines` shapes them."""

    def __init__(self, frame: dict, members: list[str], seeds: int = 0) -> None:
        self.node_id = IPHONE
        self.frame = {"id": "m1", "type": "chat", "from": IPHONE, "group": GROUP, **frame}
        self.members = members
        self.seeds = seeds

    def command(self, **command: str) -> dict:
        return {
            "custody": {"frames": [self.frame]},
            "groups": {"groups": [{"id": GROUP, "members": self.members, "departed": []}]},
            "ratchet": {"groups": {"groupSeedsSent": self.seeds}},
        }[command["cmd"]]


class SealedToTest(unittest.TestCase):
    def test_a_v1_frame_is_read_by_its_wrapped_keys(self) -> None:
        node = FakeNode({"v": 1, "groupForm": False, "wrappedTo": [PHONE, FAR]}, [IPHONE, PHONE, FAR])
        self.assertEqual(interop._sealed_to(node, "m1", {PHONE, FAR}), {"wrappedTo": 2})
        with self.assertRaisesRegex(RuntimeError, "wrapped to"):
            interop._sealed_to(node, "m1", {PHONE})

    def test_a_group_form_frame_is_read_by_the_roster_and_the_seeds_since(self) -> None:
        node = FakeNode({"v": 2, "groupForm": True, "wrappedTo": []}, [IPHONE, PHONE, FAR], seeds=6)
        self.assertEqual(interop._sealed_to(node, "m1", {PHONE, FAR}, 4), {"groupForm": True, "roster": 2, "seeds": 2})
        self.assertEqual(interop._sealed_to(node, "m1", {PHONE, FAR}), {"groupForm": True, "roster": 2})
        with self.assertRaisesRegex(RuntimeError, "1 seeds sent since, not 2"):
            interop._sealed_to(node, "m1", {PHONE, FAR}, 5)

    def test_a_group_form_frame_under_another_roster_or_with_a_wrap_fails(self) -> None:
        after_a_leave = FakeNode({"v": 2, "groupForm": True, "wrappedTo": []}, [IPHONE, PHONE, FAR])
        with self.assertRaisesRegex(RuntimeError, "under roster"):
            interop._sealed_to(after_a_leave, "m1", {PHONE})
        wrapped = FakeNode({"v": 2, "groupForm": True, "wrappedTo": [PHONE]}, [IPHONE, PHONE])
        with self.assertRaisesRegex(RuntimeError, "group form wrapped to"):
            interop._sealed_to(wrapped, "m1", {PHONE})


class RunTest(unittest.TestCase):
    def test_an_inconclusive_step_is_no_failure(self) -> None:
        run = interop.Run()
        out = io.StringIO()
        stdout, sys.stdout = sys.stdout, out
        try:

            def no_cut() -> dict:
                raise interop.Inconclusive("no cut: nothing kept")

            self.assertIsNone(run.step("kept", no_cut))
            self.assertIsNone(run.step("broken", lambda: interop._fail("broken")))
        finally:
            sys.stdout = stdout
        self.assertEqual((run.steps, run.failed, run.inconclusive), (2, 1, 1))
        self.assertEqual((run.results[0]["ok"], run.results[0]["inconclusive"], run.results[0]["reason"]), (None, True, "no cut: nothing kept"))
        self.assertIs(run.results[1]["ok"], False)


class FakeAdvertPhone:
    """A phone's `ADVERT` bridge action: `replies` answers each call in turn, and `calls` keeps the extras each sent."""

    def __init__(self, serial: str, replies: list[dict | None]) -> None:
        self.serial = serial
        self.replies = replies
        self.calls: list[dict] = []

    def advert(self, **extras: bool) -> dict | None:
        self.calls.append(extras)
        return self.replies.pop(0)


def advert(stored: bool | None, blinding: bool) -> dict:
    """An `ADVERT` read, as knit-next's `DebugBridgeReceiver` shapes the fields the guard reads."""
    return {"switch": {"value": blinding, "stored": stored}, "blinding": blinding, "form": "tag" if blinding else "clear"}


class AdvertReadTest(unittest.TestCase):
    def phone(self, error: str) -> interop.Phone:
        phone = interop.Phone("p9")
        phone.bridge = mock.Mock(side_effect=RuntimeError(error))
        return phone

    def test_a_build_without_the_action_reads_as_none_and_a_silent_phone_raises(self) -> None:
        old_build = "no bridge reply to ADVERT: Broadcasting: Intent { … }\nBroadcast completed: result=0"
        self.assertIsNone(self.phone(old_build).advert())
        with self.assertRaises(RuntimeError):
            self.phone("no bridge reply to ADVERT: ").advert()


class ClearAdvertsTest(unittest.TestCase):
    def run_guard(self, phones: list[FakeAdvertPhone], body=None, keep: bool = False) -> None:
        quiet = contextlib.redirect_stdout(io.StringIO())
        with quiet, mock.patch.object(interop.time, "sleep"), interop.ClearAdverts(phones, keep=keep):
            if body:
                body()

    def test_a_default_switch_goes_off_for_the_run_and_back_to_the_default(self) -> None:
        phone = FakeAdvertPhone("p9", [advert(None, True), {"applied": True}, {"applied": True}])
        self.run_guard([phone])
        self.assertEqual(phone.calls, [{}, {"blind": False}, {"clear": True}])

    def test_a_switch_stored_on_is_stored_on_again(self) -> None:
        phone = FakeAdvertPhone("p9", [advert(True, True), {"applied": True}, {"applied": True}])
        self.run_guard([phone])
        self.assertEqual(phone.calls[-1], {"blind": True})

    def test_a_switch_already_off_and_a_build_without_the_action_are_left_alone(self) -> None:
        off = FakeAdvertPhone("p3", [advert(False, False)])
        old = FakeAdvertPhone("p7", [None])
        self.run_guard([off, old])
        self.assertEqual(off.calls, [{}])
        self.assertEqual(old.calls, [{}])

    def test_a_failing_run_still_puts_the_switch_back(self) -> None:
        phone = FakeAdvertPhone("p9", [advert(None, True), {"applied": True}, {"applied": True}])

        def fails() -> None:
            raise RuntimeError("a step blew up")

        with self.assertRaises(RuntimeError):
            self.run_guard([phone], fails)
        self.assertEqual(phone.calls[-1], {"clear": True})

    def test_a_phone_that_will_not_go_clear_ends_the_run_with_the_earlier_phones_put_back(self) -> None:
        first = FakeAdvertPhone("p8", [advert(None, True), {"applied": True}, {"applied": True}])
        timeout = {"applied": False, "why": "timeout"}
        stuck = FakeAdvertPhone("p9", [advert(None, True), timeout, timeout, {"applied": True}])
        with self.assertRaises(RuntimeError):
            self.run_guard([first, stuck])
        self.assertEqual(first.calls[-1], {"clear": True})
        self.assertEqual(stuck.calls[-1], {"clear": True})

    def test_a_pending_rotation_is_waited_out_once_and_a_stopped_transport_only_stores(self) -> None:
        held = {"applied": False, "why": "pending"}
        pending = FakeAdvertPhone("p8", [advert(None, True), held, {"applied": True}, {"applied": True}])
        stopped = FakeAdvertPhone("p9", [advert(None, True), {"applied": False, "why": "transport not running"}, {"applied": True}])
        self.run_guard([pending, stopped])
        self.assertEqual(pending.calls, [{}, {"blind": False}, {"blind": False}, {"clear": True}])
        self.assertEqual(stopped.calls, [{}, {"blind": False}, {"clear": True}])

    def test_keep_blind_reads_nothing_and_changes_nothing(self) -> None:
        phone = FakeAdvertPhone("p9", [])
        self.run_guard([phone], keep=True)
        self.assertEqual(phone.calls, [])


class FakeKnitLog:
    """Knit's log over USB as `IPhoneLog` leaves it: a file of JSON lines, each with its wall-clock `ms`."""

    def __init__(self, messages: list[str], ago: float = 0) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.path = Path(self.directory.name) / "knit.log"
        ms = int((time.time() - ago) * 1000)
        self.path.write_text("".join(f'syslog: {{"ms": {ms}, "message": "{line}"}}\n' for line in messages))
        self.file = mock.Mock()

    def close(self) -> None:
        self.directory.cleanup()


class BlindDialedByTest(unittest.TestCase):
    """`iphone --keep-blind`'s dialer check, read off a blinding phone's `ADVERT` and its log, and the iPhone's own log."""

    ios = mock.Mock(node_id=IPHONE)
    refused = f"bt refused client {IPHONE} (sighted=true codedOnly=false heldAgeMs=null atCap=false blind=legacy)"
    accepted = f"bt accepted client {IPHONE} (sighted=true)"
    proved = f"link ~zzzz…7 proved {PHONE} on ch12"

    def judge(self, reply: dict, lines: list[str], reader: bool = False, knit: list[str] | None = None, ago: float = 0) -> dict:
        phone = FakeAdvertPhone("p9", [reply])
        log = FakeKnitLog(knit, ago=ago) if knit is not None else None
        if log:
            self.addCleanup(log.close)
        with mock.patch.object(interop, "_phone_lines", return_value=lines):
            return interop._blind_dialed_by(phone, self.ios, phone_id=PHONE, knit=log, since=time.time() - 60, reader=reader)

    def blinding(self, i_dial: bool, dialed_by_me: bool, tag_aware: bool = False) -> dict:
        return {
            "blinding": True,
            "peers": [{"peer": IPHONE, "iDial": i_dial}],
            "links": [{"nodeId": IPHONE, "dialedByMe": dialed_by_me, "tagAware": tag_aware}],
        }

    def test_a_reader_dialed_by_the_phone_passes_with_the_bit_and_no_refusal(self) -> None:
        result = self.judge(self.blinding(i_dial=True, dialed_by_me=True, tag_aware=True), ["bt state links=1"], reader=True)
        self.assertEqual((result["dialer"], result["legacyRefusals"], result["tagAware"]), ("phone", 0, True))

    def test_a_reader_fails_on_one_legacy_refusal_or_a_hello_without_the_bit(self) -> None:
        with self.assertRaises(RuntimeError):
            self.judge(self.blinding(i_dial=True, dialed_by_me=True, tag_aware=True), [self.refused], reader=True)
        with self.assertRaises(RuntimeError):
            self.judge(self.blinding(i_dial=True, dialed_by_me=True, tag_aware=False), [], reader=True)

    def test_a_readers_own_dial_is_a_tag_dial_with_its_proved_line(self) -> None:
        reply = self.blinding(i_dial=True, dialed_by_me=False, tag_aware=True)
        result = self.judge(reply, [self.accepted], reader=True, knit=["link head start over for ~zzzz…7 (dwell=12000ms)", self.proved])
        self.assertEqual((result["dialer"], result["outcome"], result["line"]), ("iphone", "tag dial", self.proved))

    @mock.patch.object(interop, "PROVED_LINE_WAIT", 0)
    def test_a_fresh_tag_dial_without_its_proved_line_fails_and_one_from_before_the_log_is_reported(self) -> None:
        reply = self.blinding(i_dial=True, dialed_by_me=False, tag_aware=True)
        with self.assertRaises(RuntimeError):
            self.judge(reply, [self.accepted], reader=True, knit=[f"link ~zzzz…7 proved {IPHONE} on ch3"])
        result = self.judge(reply, [], reader=True, knit=[])
        self.assertEqual((result["outcome"], result["line"]), ("tag dial", None))

    @mock.patch.object(interop, "PROVED_LINE_WAIT", 0)
    def test_a_relinks_tag_dial_cannot_borrow_the_first_links_proved_line(self) -> None:
        # The line came 120 s ago, before the relink's clear 60 s ago.
        with self.assertRaises(RuntimeError):
            reply = self.blinding(i_dial=True, dialed_by_me=False, tag_aware=True)
            self.judge(reply, [self.accepted], reader=True, knit=[self.proved], ago=120)

    def test_a_build_before_the_reader_never_links_by_its_own_dial(self) -> None:
        with self.assertRaises(RuntimeError):
            self.judge(self.blinding(i_dial=True, dialed_by_me=False), [self.accepted], knit=[self.proved])

    def test_the_phone_dials_as_its_order_says_and_the_iphones_refused_dials_are_counted(self) -> None:
        result = self.judge(self.blinding(i_dial=True, dialed_by_me=True), [self.refused, self.refused, "bt state links=1"])
        self.assertEqual(result["dialer"], "phone")
        self.assertEqual(result["legacyRefusals"], 2)

    def test_a_link_the_order_did_not_call_for_fails(self) -> None:
        with self.assertRaises(RuntimeError):
            self.judge(self.blinding(i_dial=True, dialed_by_me=False), [])

    def test_no_link_fails_and_a_phone_gone_clear_is_inconclusive(self) -> None:
        with self.assertRaises(RuntimeError):
            self.judge({"blinding": True, "peers": [], "links": []}, [])
        with self.assertRaises(interop.Inconclusive):
            self.judge({"blinding": False, "form": "clear"}, [])


class HeadStartLineTest(unittest.TestCase):
    """The iPhone's head-start line toward a phone, by its id or, toward a tag, by a handle a proved line ties to it."""

    def line(self, messages: list[str], blinded: bool) -> str | None:
        log = FakeKnitLog(messages)
        self.addCleanup(log.close)
        return interop._head_start_line(log, PHONE, time.time() - 60, blinded=blinded)

    def test_a_clear_or_resolved_peers_line_names_its_id(self) -> None:
        line = f"link head start over for {PHONE} (dwell=12000ms rssi=-60dBm)"
        self.assertEqual(self.line([line], blinded=False), line)
        self.assertEqual(self.line([line], blinded=True), line)

    def test_a_tags_line_is_found_by_the_handle_its_proved_line_names(self) -> None:
        start = "link head start over for ~zzzz…12 (dwell=12000ms rssi=-60dBm)"
        other = "link head start over for ~zzzz…1 (dwell=12000ms rssi=-60dBm)"
        self.assertEqual(self.line([other, start, f"link ~zzzz…12 proved {PHONE} on ch4"], blinded=True), start)
        self.assertIsNone(self.line([start, f"link ~zzzz…12 proved {IPHONE} on ch4"], blinded=True))
        self.assertIsNone(self.line([start, f"link ~zzzz…12 proved {PHONE} on ch4"], blinded=False))


class ScanIdsTest(unittest.TestCase):
    def test_a_blinded_advert_is_counted_and_left_out(self) -> None:
        nodes = [{"peer": PHONE, "flags": 0x02}, {"peer": "zzzz" + "a" * 22, "flags": interop.BLINDED | 0x02}, {"peer": IPHONE}]
        heard, blinded = interop.ids_heard(nodes)
        self.assertEqual(set(heard), {PHONE, IPHONE})
        self.assertEqual(blinded, 1)


@unittest.skipUnless(importlib.util.find_spec("PIL"), "the noise picture needs Pillow")
class NoisePictureTest(unittest.TestCase):
    def test_a_sized_picture_lands_near_its_size_and_within_androids_side(self) -> None:
        from PIL import Image  # noqa: PLC0415 - only this test needs it

        picture = interop._noise_jpeg("test-resume", interop.RESUME_PHOTO_BYTES)
        width, height = Image.open(io.BytesIO(picture)).size
        self.assertLessEqual(abs(len(picture) - interop.RESUME_PHOTO_BYTES), interop.RESUME_PHOTO_BYTES // 20)
        self.assertEqual(width, height)
        self.assertLessEqual(width, interop.NOISE_MAX_SIDE)
        self.assertEqual(picture, interop._noise_jpeg("test-resume", interop.RESUME_PHOTO_BYTES))

    def test_the_default_picture_is_the_small_one(self) -> None:
        from PIL import Image  # noqa: PLC0415 - only this test needs it

        self.assertEqual(Image.open(io.BytesIO(interop._noise_jpeg("test"))).size, (320, 240))


class FakeAdvertIPhone:
    """The iPhone's bridge as `IPhoneAdvert` and the rotation helpers use it: `replies` answers each `advert` call in turn,
    `rotations` each `advert-rotate`, and `calls` keeps what each asked."""

    node_id = IPHONE

    def __init__(self, replies: list[dict | None], rotations: list[dict] | None = None) -> None:
        self.replies = replies
        self.rotations = rotations or []
        self.calls: list[dict] = []
        self.stops = 0

    def advert(self, blind: bool | None = None, clear: bool = False) -> dict | None:
        self.calls.append({"clear": True} if clear else {} if blind is None else {"blind": blind})
        return self.replies.pop(0)

    def advert_rotate(self) -> dict:
        self.calls.append({"rotate": True})
        return self.rotations.pop(0)

    def stop(self) -> None:
        self.stops += 1


def ios_advert(stored: bool | None, value: bool, blinding: bool) -> dict:
    """An `advert` read, as `MeshControl+Advert.swift` shapes the fields the guard reads."""
    return {"switch": {"value": value, "stored": stored, "default": False}, "blinding": blinding, "form": "tag" if blinding else "clear"}


class IPhoneAdvertTest(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.left = Path(self.directory.name) / "left.json"
        self.fronts = 0

    def front(self) -> dict:
        self.fronts += 1
        return {"opened": "knit"}

    def guard(self, ios: FakeAdvertIPhone, want: bool = False, connect=None) -> interop.IPhoneAdvert:
        return interop.IPhoneAdvert(connect or (lambda: ios), want=want, front=self.front, left=self.left)

    def run_guard(self, ios: FakeAdvertIPhone, want: bool = False, body=None, connect=None) -> str:
        out = io.StringIO()
        with contextlib.redirect_stdout(out), mock.patch.object(interop.time, "sleep"), self.guard(ios, want, connect):
            if body:
                body()
        return out.getvalue()

    def test_a_switch_stored_on_goes_off_for_the_run_and_on_again_with_knit_brought_forward(self) -> None:
        ios = FakeAdvertIPhone([ios_advert(True, True, True), {"applied": True}, {"applied": True}])

        def noted() -> None:
            self.assertEqual(json.loads(self.left.read_text())["stored"], True, "noted before the run")

        self.run_guard(ios, body=noted)
        self.assertEqual(ios.calls, [{}, {"blind": False}, {"blind": True}])
        self.assertEqual(self.fronts, 2, "brought forward before the flip and before the restore")
        self.assertFalse(self.left.exists(), "forgotten once put back")

    def test_a_bridge_that_does_not_answer_brings_knit_forward_once_and_connects_again(self) -> None:
        ios = FakeAdvertIPhone([ios_advert(None, False, False)])
        tries: list[int] = []

        def connect() -> FakeAdvertIPhone:
            tries.append(self.fronts)
            if self.fronts == 0:
                raise TimeoutError("a suspended Knit answers nothing")
            return ios

        self.run_guard(ios, connect=connect)
        self.assertEqual((tries, ios.calls), ([0, 1], [{}]))

    def test_the_default_switch_off_and_a_build_without_advert_are_left_alone(self) -> None:
        off = FakeAdvertIPhone([ios_advert(None, False, False)])
        self.run_guard(off)
        old = FakeAdvertIPhone([None])
        self.run_guard(old)
        self.assertEqual((off.calls, old.calls, self.fronts), ([{}], [{}], 0))
        self.assertFalse(self.left.exists())

    def test_iphone_rotate_turns_the_default_on_and_clears_it_after(self) -> None:
        ios = FakeAdvertIPhone([ios_advert(None, False, False), {"applied": True}, {"applied": True}])
        self.run_guard(ios, want=True)
        self.assertEqual(ios.calls, [{}, {"blind": True}, {"clear": True}])

    def test_a_restore_that_cannot_reach_the_bridge_prints_the_line_and_the_next_run_restores_first(self) -> None:
        ios = FakeAdvertIPhone([ios_advert(False, True, True), {"applied": True}])
        connects = [ios]

        def connect() -> FakeAdvertIPhone:
            if not connects:
                raise ConnectionError("nothing answers at the bridge")
            return connects.pop(0)

        out = self.run_guard(ios, connect=connect)
        lines = [json.loads(line) for line in out.splitlines()]
        self.assertIn("""scripts/interop.py bridge '{"cmd":"advert","blind":"off"}'""", [line.get("byHand") for line in lines])
        self.assertTrue(self.left.exists(), "kept for the next run")
        later = FakeAdvertIPhone([{"applied": True}, ios_advert(False, False, False)])
        self.run_guard(later)
        self.assertEqual(later.calls, [{"blind": False}, {}], "the leftover first, then the read")
        self.assertFalse(self.left.exists())

    def test_another_iphones_note_waits_for_that_phone(self) -> None:
        self.left.write_text(json.dumps({"stored": True, "nodeId": PHONE}))
        ios = FakeAdvertIPhone([ios_advert(None, False, False)])
        self.run_guard(ios)
        self.assertEqual(ios.calls, [{}])
        self.assertTrue(self.left.exists())

    def test_a_switch_that_will_not_follow_ends_the_run_with_the_switch_put_back(self) -> None:
        timeout = {"applied": False, "why": "timeout"}
        ios = FakeAdvertIPhone([ios_advert(None, True, True), timeout, timeout, {"applied": True}])
        with self.assertRaises(RuntimeError):
            self.run_guard(ios)
        self.assertEqual(ios.calls[-1], {"clear": True})

    def test_a_stopped_mesh_only_stores(self) -> None:
        ios = FakeAdvertIPhone([ios_advert(True, True, True), {"applied": False, "why": "transport not running"}, {"applied": True}])
        self.run_guard(ios)
        self.assertEqual(ios.calls, [{}, {"blind": False}, {"blind": True}])

    def test_the_guard_holds_only_the_runs_that_drive_the_iphone_and_judge_ids(self) -> None:
        def arguments(command: str, keep: bool = False) -> mock.Mock:
            return mock.Mock(command=command, keep_blind=keep, udid=None, host=None)

        self.assertIsInstance(interop.iphone_advert_guard(arguments("iphone")), interop.IPhoneAdvert)
        for left_alone in (arguments("iphone", keep=True), arguments("check"), arguments("bridge"), arguments("iphone-rotate")):
            self.assertNotIsInstance(interop.iphone_advert_guard(left_alone), interop.IPhoneAdvert)


class IPhoneAdvertCommandTest(unittest.TestCase):
    def ios(self, reply: dict) -> interop.IPhone:
        ios = interop.IPhone("udid")
        ios.command = mock.Mock(return_value=reply)
        return ios

    def test_the_switch_words_and_a_build_before_the_command(self) -> None:
        ios = self.ios({"ok": True, "reply": "advert"})
        ios.advert(blind=True)
        ios.advert(blind=False)
        ios.advert(clear=True)
        self.assertEqual([call.kwargs.get("blind") for call in ios.command.call_args_list], ["on", "off", "clear"])
        self.assertIsNone(self.ios({"ok": False, "error": "unknown command advert"}).advert())
        with self.assertRaises(RuntimeError):
            self.ios({"ok": False, "error": "this node has no blinded advert"}).advert()


class IPhoneRotateTest(unittest.TestCase):
    def settled(self, payload: int, resolvable: bool = True) -> dict:
        gatt = {"appliedTag": True, "pendingAdd": None, "doorbell": 1, "payload": payload}
        return {"form": "tag", "epoch": payload, "resolvable": resolvable, "source": "slotted", "restartsLeft": 2, "gatt": gatt}

    def test_a_refusal_time_ends_is_waited_out_and_the_rotation_recorded(self) -> None:
        ios = FakeAdvertIPhone([self.settled(5, resolvable=False)], [{"rotated": False, "why": "throttled"}, {"rotated": True}])
        with mock.patch.object(interop.time, "sleep"):
            record = interop._rotate_once(ios, 300)
        self.assertEqual((record["payload"], record["random"], record["waited"]), (5, True, {"throttled": 1}))

    def test_a_refusal_no_wait_ends_fails(self) -> None:
        ios = FakeAdvertIPhone([], [{"rotated": False, "why": "clear"}])
        with self.assertRaises(RuntimeError):
            interop._rotate_once(ios, 300)

    def test_the_doorbell_keeps_its_service_and_each_payload_is_new(self) -> None:
        first = {"doorbell": 1, "payload": 2}
        self.assertEqual(interop._doorbell_kept(first, [{"doorbell": 1, "payload": 4}])["payloads"], [2, 4])
        with self.assertRaises(RuntimeError):
            interop._doorbell_kept(first, [{"doorbell": 3, "payload": 4}])
        with self.assertRaises(RuntimeError):
            interop._doorbell_kept(first, [{"doorbell": 1, "payload": 2}])

    def test_the_logs_lines_are_read_as_frozen(self) -> None:
        entries = [
            {"message": "ble serving the payload's service 4"},
            {"message": "ble removed the payload's service 2"},
            {"message": "ble looks again at the services of 6F1E: they changed mid-search"},
            {"message": "ble rung by 6F1E"},
            {"message": "ble rung by 9A0C"},
        ]
        self.assertEqual(interop._payloads_turned(entries, [{"payload": 4}]), {"served": 1, "removed": 1})
        with self.assertRaises(RuntimeError):
            interop._payloads_turned(entries, [{"payload": 6}])
        self.assertEqual(interop._no_match_by_order(entries), {"looksAgain": 1})
        with self.assertRaises(RuntimeError):
            interop._no_match_by_order([{"message": "ble matched an added service by order, not identity: 3"}])
        phone = mock.Mock()
        with mock.patch.object(interop, "_phone_log", side_effect=lambda _, needle: [needle] if needle.startswith("bt ring") else []):
            self.assertEqual(interop._rings_heard(lambda: entries, phone, IPHONE, 1, 1)["heard"], 2)
            with self.assertRaises(RuntimeError):
                interop._rings_heard(lambda: entries, phone, IPHONE, 2, 2)
            # Two rings decided while the doorbell lookup ran went as one write: heard.
            self.assertEqual(interop._rings_heard(lambda: entries, phone, IPHONE, 1, 2)["peerRings"], 2)
            # Rings decided but no write logged: the peer is not at debug, or the line moved.
            with self.assertRaises(RuntimeError):
                interop._rings_heard(lambda: entries, phone, IPHONE, 0, 1)
        with mock.patch.object(interop, "_phone_log", return_value=[]), self.assertRaises(interop.Inconclusive):
            interop._rings_heard(lambda: entries, phone, IPHONE, 0, 0)

    def test_a_head_start_dial_to_a_linked_node_is_a_redial(self) -> None:
        node = IPHONE
        unlinked = [f"link down {node} on ch3", f"link head start over for {node} (dwell=24000ms rssi=-28dBm)", f"link up {node} on ch5"]
        self.assertEqual(interop._redials_while_linked(unlinked, node), {})
        # The handle of a tag nobody resolved is not the node.
        self.assertEqual(interop._redials_while_linked(["link head start over for ~zzzz…3 (dwell=24000ms rssi=-28dBm)"], node), {})
        relinked = [*unlinked, f"link head start over for {node} (dwell=24000ms rssi=-28dBm)", "link dialing ~zzzz…3 on ch6"]
        with self.assertRaises(RuntimeError):
            interop._redials_while_linked(relinked, node)
        # Held from the start: a crossing link that ends leaves the first one held.
        crossing = [f"link up {node} on ch5", f"link down {node} on ch5", f"link head start over for {node} (dwell=24000ms rssi=-28dBm)"]
        with self.assertRaises(RuntimeError):
            interop._redials_while_linked(crossing, node)

    def test_the_peers_doorbell_writes_are_its_ringing_lines_less_its_failures(self) -> None:
        messages = ["bluez ringing dev_42_AC", "bluez rung by dev_42_AC", "bluez ringing dev_42_AC", "bluez could not ring dev_42_AC: gone"]
        self.assertEqual(interop._doorbell_writes(messages), 1)

    def test_the_flip_line_is_no_fault_of_ours(self) -> None:
        message = "link ch4 closed: the advert flipped to a tag"
        reasons = [describe(match) for pattern, describe in interop.IOS_CHANNEL_ENDINGS if (match := pattern.match(message))]
        self.assertEqual(reasons, ["flipped: the advert's switch"])


class BlindingIPhoneTest(unittest.TestCase):
    """`iphone --keep-blind` with an iPhone whose own switch is on, toward a phone that airs its id."""

    def reply(self, dialed_by_me: bool, i_dial: bool = True, blinding: bool = True) -> dict:
        return {
            "blinding": blinding,
            "peers": [{"peer": PHONE, "iDial": i_dial}],
            "links": [{"nodeId": PHONE, "dialedByMe": dialed_by_me, "tagAware": True}],
        }

    def test_the_blinding_iphone_dials_a_clear_phone(self) -> None:
        ios = FakeAdvertIPhone([self.reply(dialed_by_me=True)])
        self.assertEqual(interop._ios_blind_dialed_by(ios, PHONE)["dialer"], "iphone")
        for reply in (self.reply(dialed_by_me=False), self.reply(dialed_by_me=True, i_dial=False)):
            with self.assertRaises(RuntimeError):
                interop._ios_blind_dialed_by(FakeAdvertIPhone([reply]), PHONE)
        with self.assertRaises(interop.Inconclusive):
            interop._ios_blind_dialed_by(FakeAdvertIPhone([self.reply(True, blinding=False)]), PHONE)

    def test_an_edge_past_the_wait_is_inconclusive_and_one_within_it_is_judged(self) -> None:
        far = {"nextEdgeAtMs": int((time.time() + 900) * 1000)}
        with self.assertRaises(interop.Inconclusive):
            interop._tag_next_across_edge(FakeAdvertIPhone([far]), mock.Mock(), PHONE, 60)
        near = {"nextEdgeAtMs": int(time.time() * 1000), "counters": {"tagNextAnnounced": 0, "rotationsBySlot": 0}}
        after = {"counters": {"tagNextAnnounced": 1, "rotationsBySlot": 1}, "links": [{"nodeId": PHONE}]}
        phone = mock.Mock()
        phone.advert.return_value = {"links": [{"nodeId": IPHONE, "blinded": True}]}
        with mock.patch.object(interop.time, "sleep"):
            judged = interop._tag_next_across_edge(FakeAdvertIPhone([near, after]), phone, PHONE, 60)
        self.assertEqual(judged, {"tagNextAnnounced": 1, "rotationsBySlot": 1, "phoneKnowsTag": True})
        phone.advert.return_value = {"links": [{"nodeId": IPHONE, "blinded": None}]}
        with mock.patch.object(interop.time, "sleep"), self.assertRaises(RuntimeError):
            interop._tag_next_across_edge(FakeAdvertIPhone([near, after]), phone, PHONE, 60)


# A slot edge on the wall clock (1 800 000 000 is a multiple of 900 s), and an iPhone's address.
EDGE = 1_800_000_000.0
ADDRESS = "4D:93:1A:2B:3C:4D"
HANDLE = "~zzzz…3"


def capture(*lines: tuple[float, str], end: float | None = None) -> list[tuple[float, str]]:
    """A phone's capture as `LogcatCapture.lines` gives it, ending at `end` with a state line."""
    return [*lines, *([(end, "bt state links=[] gattBudget=0/12")] if end is not None else [])]


def blinded_read(at: float, address: str = ADDRESS) -> tuple[float, str]:
    return (at, f"bt gatt read {address} blinded (psm 192)")


def link(up: float, down: float | None, dialer: str = "phone") -> list[tuple[float, str]]:
    opened = f"bt connect ok {IPHONE} durMs=700 sealed=true" if dialer == "phone" else f"bt accepted client {IPHONE} (accept, sighted=true)"
    lines = [(up - 0.5, opened), (up, f"bt link up: {IPHONE} (2 live)")]
    return lines + ([(down, f"bt link down: {IPHONE} (closed)")] if down is not None else [])


class BlindedGattLinesTest(unittest.TestCase):
    """The harness's reading of Android's blinded GATT lines (the `blind-gatt-reads` contract, §9, at knit-next `f018bc8ce`)."""

    def test_a_blinded_read_ends_a_read_and_names_no_node(self) -> None:
        blinded = interop.GATT_READ_END.match(f"bt gatt read {ADDRESS} blinded (psm 192)")
        clear = interop.GATT_READ_END.match(f"bt gatt read {ADDRESS} → {IPHONE} (psm 192)")
        self.assertEqual(blinded and (blinded.group(1), blinded.group(2), blinded.group(3)), (ADDRESS, None, "blinded"))
        self.assertEqual(clear and (clear.group(2), clear.group(3)), (IPHONE, None))
        for line in (f"bt gatt read {ADDRESS} failed (connect)", f"bt gatt read {ADDRESS} stranger (malformed-blinded)"):
            self.assertIsNotNone(interop.GATT_READ_END.match(line))

    def test_the_refunds_keep_apart(self) -> None:
        tagged = f"bt gatt confirmed {ADDRESS} (tag) → {IPHONE}"
        self.assertIsNone(interop.GATT_CONFIRMED.match(tagged))
        self.assertIsNotNone(interop.GATT_CONFIRMED_TAG.match(tagged))
        lines = [blinded_read(EDGE), (EDGE + 1, f"bt gatt confirmed {ADDRESS} → {IPHONE}")]
        self.assertEqual(len(interop._charged_reads(lines)), 1, "a clear refund never takes a blinded charge")
        self.assertEqual(interop._charged_reads([*lines, (EDGE + 2, tagged)]), [])
        clear = [(EDGE, f"bt gatt read {ADDRESS} → {IPHONE} (psm 192)"), (EDGE + 1, tagged)]
        self.assertEqual(len(interop._charged_reads(clear)), 1, "a tag refund never takes a clear charge")

    def test_a_blinded_read_holds_its_address(self) -> None:
        phone = mock.Mock()
        lines = [f"bt gatt read {ADDRESS} blinded (psm 192)"]
        with mock.patch.object(interop, "_phone_log", return_value=lines), mock.patch.object(interop.time, "sleep"):
            with self.assertRaises(TimeoutError):
                interop._address_released(phone, ADDRESS, 0)
            lines.append(f"bt gatt forget {ADDRESS} (edge)")
            interop._address_released(phone, ADDRESS, 0)

    def test_the_payloads_held_for_the_iphone(self) -> None:
        lines = [
            f"bt gatt read {ADDRESS} blinded (psm 192)",
            f"bt gatt read 11:22:33:44:55:66 → {IPHONE} (psm 192)",
            "bt gatt read 77:88:99:AA:BB:CC blinded (psm 193)",
            "bt gatt forget 77:88:99:AA:BB:CC (dial)",
            f"bt gatt read 11:22:33:44:55:66 → {PHONE} (psm 131)",
        ]
        self.assertEqual(interop._ios_payloads_held(lines, IPHONE), {ADDRESS})


class EdgeForgetsTest(unittest.TestCase):
    """Rule 4 judged from a phone's capture: 35 to 65 s past the first edge after the read."""

    def judge(self, *lines: tuple[float, str], end: float = EDGE + 2000) -> dict:
        return interop._edge_forgets(capture(*lines, end=end), IPHONE)

    def forget(self, past: float) -> tuple[float, str]:
        return (EDGE + 900 + past, f"bt gatt forget {ADDRESS} (edge)")

    def test_a_forget_inside_the_window_is_on_time(self) -> None:
        self.assertEqual(self.judge(blinded_read(EDGE + 100), self.forget(50))["onTime"], 1)

    def test_an_early_a_late_and_a_second_forget_fail(self) -> None:
        for lines in ((self.forget(20),), (self.forget(100),), (self.forget(40), self.forget(50))):
            with self.subTest(lines=lines), self.assertRaises(RuntimeError):
                self.judge(blinded_read(EDGE + 100), *lines)

    def test_a_late_forget_a_link_spared_passes(self) -> None:
        detail = self.judge(blinded_read(EDGE + 100), *link(EDGE + 200, EDGE + 900 + 110), self.forget(115))
        self.assertEqual(detail["spared"], 1)

    def test_a_payload_never_forgotten_past_its_window_fails_unless_read_again_or_spared(self) -> None:
        with self.assertRaises(RuntimeError):
            self.judge(blinded_read(EDGE + 100), end=EDGE + 900 + 100)
        again = self.judge(blinded_read(EDGE + 100), blinded_read(EDGE + 960), self.forget(900 + 50), end=EDGE + 2000)
        self.assertEqual(again["onTime"], 1)
        spared = self.judge(blinded_read(EDGE + 100), *link(EDGE + 200, None), self.forget(300), end=EDGE + 1300)
        self.assertEqual(spared["spared"], 1)

    def test_nothing_to_judge_is_inconclusive(self) -> None:
        with self.assertRaises(interop.Inconclusive):
            self.judge(blinded_read(EDGE + 100), end=EDGE + 300)


class BlindedRefundsTest(unittest.TestCase):
    def judge(self, *lines: tuple[float, str]) -> dict:
        return interop._blinded_refunds(capture(*lines, end=EDGE + 800), IPHONE)

    def refund(self, at: float) -> tuple[float, str]:
        return (at, f"bt gatt confirmed {ADDRESS} (tag) → {IPHONE}")

    def test_a_link_refunds_its_slots_read(self) -> None:
        self.assertEqual(self.judge(blinded_read(EDGE + 100), *link(EDGE + 130, None), self.refund(EDGE + 130.2))["refunded"], 1)

    def test_a_link_that_leaves_its_read_charged_fails(self) -> None:
        with self.assertRaises(RuntimeError):
            self.judge(blinded_read(EDGE + 100), *link(EDGE + 130, None))

    def test_a_read_at_the_slots_start_is_excused_and_a_relink_from_a_refunded_read_skipped(self) -> None:
        with self.assertRaises(interop.Inconclusive):
            self.judge(blinded_read(EDGE + 20), *link(EDGE + 60, None))
        detail = self.judge(blinded_read(EDGE + 100), *link(EDGE + 130, EDGE + 200), self.refund(EDGE + 130.2), *link(EDGE + 260, None))
        self.assertEqual(detail["refunded"], 1)


class BudgetAgreesTest(unittest.TestCase):
    def state(self, at: float, used: int) -> tuple[float, str]:
        return (at, f"bt state links=[] gattReads=3 gattBudget={used}/12")

    def test_the_budget_counts_charges_less_refunds(self) -> None:
        lines = [
            (EDGE, "bt state links=[] gattBudget=0/12"),
            blinded_read(EDGE + 10),
            (EDGE + 11, f"bt gatt confirmed {ADDRESS} (tag) → {IPHONE}"),
            (EDGE + 20, "bt gatt read 01:02:03:04:05:06 stranger (no-service)"),
            self.state(EDGE + 300, 1),
            self.state(EDGE + 700, 0),
        ]
        self.assertEqual(interop._budget_agrees(lines)["checked"], 3)

    def test_a_budget_that_disagrees_fails_and_reads_before_the_capture_may_add(self) -> None:
        with self.assertRaises(RuntimeError):
            interop._budget_agrees([(EDGE, "bt state x"), blinded_read(EDGE + 10), self.state(EDGE + 300, 0)])
        self.assertEqual(interop._budget_agrees([self.state(EDGE, 4)])["mostUsed"], 4)


class BlindResolutionsTest(unittest.TestCase):
    def resolved(self, at: float, key: str, how: str) -> tuple[float, str]:
        return (at, f"bt gatt blinded {ADDRESS} → {key} ({how})")

    def test_the_contact_resolves_by_key_alone(self) -> None:
        self.assertEqual(interop._contact_resolves(interop._gatt_resolutions([self.resolved(EDGE, IPHONE, "key")]), IPHONE, False)["resolutions"], {"key": 1})
        held = interop._gatt_resolutions([self.resolved(EDGE, IPHONE, "key"), self.resolved(EDGE + 1, HANDLE, "handle")])
        with self.assertRaises(RuntimeError):
            interop._contact_resolves(held, IPHONE, False)
        self.assertEqual(interop._contact_resolves(held, IPHONE, True)["resolutions"], {"key": 1, "handle": 1})

    def test_the_stranger_holds_a_handle_until_its_first_link_and_never_resolves_by_key(self) -> None:
        good = interop._gatt_resolutions([self.resolved(EDGE, HANDLE, "handle"), self.resolved(EDGE + 500, IPHONE, "claim")])
        self.assertEqual(interop._stranger_resolves(good, IPHONE, EDGE + 100)["laterByClaimOrHint"], 1)
        for lines, first in (
            ([self.resolved(EDGE, IPHONE, "key")], None),
            ([self.resolved(EDGE, IPHONE, "claim")], EDGE + 100),
            ([self.resolved(EDGE, HANDLE, "handle"), self.resolved(EDGE + 500, PHONE, "hint")], EDGE + 100),
        ):
            with self.subTest(lines=lines), self.assertRaises(RuntimeError):
                interop._stranger_resolves(interop._gatt_resolutions(lines), IPHONE, first)


class BlindLinksTest(unittest.TestCase):
    def test_each_link_and_its_dialer(self) -> None:
        links = interop._ios_links([*link(EDGE, EDGE + 10), *link(EDGE + 20, None, dialer="iphone")], IPHONE)
        self.assertEqual([(entry["dialer"], entry["why"]) for entry in links], [("phone", "closed"), ("iphone", None)])

    def test_a_link_held_across_an_edge_and_one_dropped_there(self) -> None:
        held = capture(*link(EDGE - 600, None), end=EDGE + 900 + 100)
        self.assertEqual(interop._held_across_edges(interop._ios_links(held, IPHONE), held, 2)["edgesHeld"], 2)
        dropped = capture(*link(EDGE - 600, EDGE + 30), end=EDGE + 100)
        with self.assertRaises(RuntimeError):
            interop._held_across_edges(interop._ios_links(dropped, IPHONE), dropped, 1)
        with self.assertRaises(interop.Inconclusive):
            interop._held_across_edges(interop._ios_links(held, IPHONE), held, 3)

    def test_a_drop_at_the_iphones_address_change_leaves_its_edge_unjudged(self) -> None:
        reading = (EDGE + 28, "bt gatt reading 6A:00:11:22:33:44")
        lines = capture(*link(EDGE - 600, EDGE + 30), reading, blinded_read(EDGE + 40, "6A:00:11:22:33:44"), end=EDGE + 100)
        with self.assertRaises(interop.Inconclusive):
            interop._held_across_edges(interop._ios_links(lines, IPHONE), lines, 1)
        self.assertTrue(interop._at_address_change(lines, EDGE + 30))
        self.assertFalse(interop._at_address_change(lines, EDGE - 100))

    def test_a_drop_then_a_read_of_its_address_stays_a_failure(self) -> None:
        lines = capture(*link(EDGE - 600, EDGE + 30), (EDGE + 40, f"bt gatt reading {ADDRESS}"), blinded_read(EDGE + 45), end=EDGE + 100)
        with self.assertRaises(RuntimeError):
            interop._held_across_edges(interop._ios_links(lines, IPHONE), lines, 1)

    def test_a_drop_the_run_cycled_leaves_its_edge_unjudged(self) -> None:
        lines = capture(*link(EDGE - 600, EDGE + 16), *link(EDGE + 40, None, dialer="iphone"), end=EDGE + 900 + 100)
        links = interop._ios_links(lines, IPHONE)
        with self.assertRaises(RuntimeError):
            interop._held_across_edges(links, lines, 1)
        self.assertEqual(interop._held_across_edges(links, lines, 1, [EDGE + 15])["cycled"], 1)

    def test_a_drop_inside_the_phones_adapter_restart_leaves_its_edge_unjudged(self) -> None:
        # Run 70c5df's Pixel 3: its sockets reset 30 ms before `bluetooth adapter off`, and it was back 2.5 s later.
        off = (EDGE + 69.633, "bluetooth adapter off")
        on = (EDGE + 72.086, "bluetooth adapter on")
        lines = capture(*link(EDGE - 600, EDGE + 69.6), off, (EDGE + 69.646, "bluetooth adapter off"), on, end=EDGE + 300)
        links = interop._ios_links(lines, IPHONE)
        self.assertEqual(interop._adapter_restarts(lines), [(EDGE + 69.633, EDGE + 72.086)])
        with self.assertRaises(interop.Inconclusive) as caught:
            interop._held_across_edges(links, lines, 1)
        self.assertIn("1 ended in an adapter restart", str(caught.exception))

    def test_a_drop_before_the_adapter_went_off_still_fails(self) -> None:
        lines = capture(*link(EDGE - 600, EDGE + 50), (EDGE + 60, "bluetooth adapter off"), (EDGE + 62, "bluetooth adapter on"), end=EDGE + 300)
        with self.assertRaises(RuntimeError):
            interop._held_across_edges(interop._ios_links(lines, IPHONE), lines, 1)
        self.assertEqual(interop._adapter_restarts([(EDGE, "bluetooth adapter off"), (EDGE + 5, "bt state x")]), [(EDGE, EDGE + 5)])

    def test_a_link_torn_down_for_the_adapter_after_its_on_is_excused(self) -> None:
        # A fast bounce: Android's off handler logs the teardown from a coroutine, after `on`.
        lines = capture(
            (EDGE - 600.5, f"bt connect ok {IPHONE} durMs=700 sealed=true"),
            (EDGE - 600, f"bt link up: {IPHONE} (2 live)"),
            (EDGE + 30, "bluetooth adapter off"),
            (EDGE + 30.4, "bluetooth adapter on"),
            (EDGE + 30.9, f"bt link down: {IPHONE} (adapter off)"),
            end=EDGE + 300,
        )
        with self.assertRaises(interop.Inconclusive) as caught:
            interop._held_across_edges(interop._ios_links(lines, IPHONE), lines, 1)
        self.assertIn("1 ended in an adapter restart", str(caught.exception))

    def test_each_adapter_restart_is_its_own_inconclusive_step(self) -> None:
        lines = capture(*link(EDGE - 600, EDGE + 69.6), (EDGE + 69.633, "bluetooth adapter off"), (EDGE + 72.086, "bluetooth adapter on"), end=EDGE + 300)
        with self.assertRaises(interop.Inconclusive) as caught:
            interop._adapter_restarted(lines, IPHONE)
        self.assertIn("ending 1 links", str(caught.exception))
        self.assertEqual(interop._adapter_restarted(capture(*link(EDGE - 600, None), end=EDGE + 300), IPHONE), {"restarts": 0})

    def test_the_iphone_dialing_back_inside_rule_4s_window_and_the_control(self) -> None:
        lines = capture(*link(EDGE - 600, EDGE + 16), *link(EDGE + 40, EDGE + 900 + 15, dialer="iphone"), *link(EDGE + 900 + 40, None))
        links = interop._ios_links(lines, IPHONE)
        self.assertEqual(interop._iphone_dialed_back(lines, IPHONE, [EDGE])["iphoneDialedBack"], 1)
        with self.assertRaises(interop.Inconclusive):
            interop._iphone_dialed_back(lines, IPHONE, [EDGE + 900])
        self.assertEqual(interop._dialed_back(lines, IPHONE, [EDGE + 900])["phoneDialedBack"], 1)
        self.assertEqual(interop._dials_again_unlinked(links)["phoneDialedAfterADrop"], 1)
        with self.assertRaises(interop.Inconclusive):
            interop._dials_again_unlinked(links[:2])

    def test_the_edge_kind_still_owed_comes_next(self) -> None:
        kinds = [interop._early_edge(index, late, 2, orders=False, dialed_back=False) for index, late in ((1, 0), (2, 1), (3, 1))]
        self.assertEqual(kinds, [False, True, False], "late first, then alternating, until two late edges")
        self.assertFalse(interop._early_edge(4, 2, 2, orders=False, dialed_back=True), "only the orders owed: a late edge")
        self.assertFalse(interop._early_edge(5, 3, 2, orders=False, dialed_back=True))
        self.assertTrue(interop._early_edge(5, 3, 2, orders=True, dialed_back=False), "only the dial-back owed: an early edge")
        self.assertEqual([interop._early_edge(i, 2, 2, orders=False, dialed_back=False) for i in (4, 5)], [True, False], "both owed: alternating")
        self.assertFalse(interop._early_edge(2, 0, 2, orders=False, dialed_back=False, no_relink=True))

    def test_a_dial_to_the_linked_iphone_by_id_or_handle_is_a_redial(self) -> None:
        resolved = (EDGE - 10, f"bt gatt blinded {ADDRESS} → {HANDLE} (handle)")
        crossing = (EDGE - 1, f"bt initiating to {HANDLE} (psm 192 rssi=-60 a2dp=false links=1)")
        self.assertEqual(interop._no_android_redials([resolved, crossing, *link(EDGE, None)], IPHONE), {"keys": 2})
        for key in (IPHONE, HANDLE):
            dial = (EDGE + 5, f"bt initiating to {key} (psm 192 rssi=-60 a2dp=false links=1)")
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                interop._no_android_redials([resolved, *link(EDGE, None), dial], IPHONE)

    def test_both_orders_wants_a_dial_each_way_by_the_order(self) -> None:
        self.assertEqual(interop._both_orders([{"dialer": "phone"}, {"dialer": "iphone"}])["headStarts"], 0)
        early = {"dialer": "iphone", "outcome": "early"}
        self.assertEqual(interop._by_order([{"dialer": "phone"}, early]), {"phone"}, "an early relink's dialer is no order's")
        with self.assertRaises(interop.Inconclusive):
            interop._both_orders([{"dialer": "phone"}, {"dialer": "iphone", "outcome": "tag dial"}])


class BlindDoorbellAndSealTest(unittest.TestCase):
    def test_a_settle_must_find_the_doorbell(self) -> None:
        settle = (EDGE, f"bt doorbell settling {IPHONE} (3100ms since link up)")
        found = (EDGE + 7, f"bt doorbell found {IPHONE} ({ADDRESS})")
        self.assertEqual(interop._doorbell_settles([settle, found], IPHONE), {"settles": 1})
        with self.assertRaises(RuntimeError):
            interop._doorbell_settles([settle], IPHONE)
        with self.assertRaises(RuntimeError):
            interop._doorbell_settles([settle, (EDGE + 10, f"bt doorbell absent {IPHONE}")], IPHONE)
        with self.assertRaises(interop.Inconclusive):
            interop._doorbell_settles([found], IPHONE)

    def test_every_phone_ring_is_heard(self) -> None:
        rings = {"contact": [(EDGE, f"bt ring {IPHONE}")] * 3, "stranger": [(EDGE, f"bt ring {IPHONE}")]}
        self.assertEqual(interop._blind_rings_heard(rings, IPHONE, 5)["heard"], 5)
        with self.assertRaises(RuntimeError):
            interop._blind_rings_heard(rings, IPHONE, 3)

    def test_the_seal_on_both_ends(self) -> None:
        before = {"linksSealed": 2, "linkSealFailed": 0, "linkSealRefused": 0}
        after = {"linksSealed": 5, "linkSealFailed": 0, "linkSealRefused": 0}
        self.assertEqual(interop._ios_sealed(after, before, 3)["linkUps"], 3)
        with self.assertRaises(RuntimeError):
            interop._ios_sealed(after, before, 4)
        with self.assertRaises(RuntimeError):
            interop._ios_sealed({**after, "linkSealRefused": 1}, before, 3)
        plain = [(EDGE, f"bt connect ok {IPHONE} durMs=500 sealed=false")]
        with self.assertRaises(RuntimeError):
            interop._phone_sealed(after, before, plain, IPHONE)
        self.assertEqual(interop._phone_sealed(after, before, [], IPHONE)["linksSealed"], 3)

    def test_a_legacy_refusal_on_either_side_fails(self) -> None:
        refused = {"contact": [(EDGE, f"bt refused client {IPHONE} (refuse, blind=legacy)")]}
        with self.assertRaises(RuntimeError):
            interop._no_legacy(refused, IPHONE, {}, {})
        with self.assertRaises(RuntimeError):
            interop._no_legacy({"contact": []}, IPHONE, {"refusedLegacy": 1}, {"refusedLegacy": 2})
        self.assertEqual(interop._no_legacy({"contact": []}, IPHONE, {}, {}), {})


class TagNextRoundTest(unittest.TestCase):
    def test_a_send_counts_inside_the_round_before_the_edge(self) -> None:
        lines = [
            (EDGE - 400, f"bt tag next → {IPHONE}"),
            (EDGE - 210, f"bt tag next → {IPHONE}"),
            (EDGE - 210, f"bt tag next → {PHONE}"),
            (EDGE + 30, f"bt tag next → {IPHONE}"),
            (EDGE + 60, f"bt tag next → {IPHONE}"),
        ]
        self.assertEqual(interop._tag_nexts_sent(lines, IPHONE, EDGE), [-210.0, 30.0])
        self.assertEqual(interop._announced(interop._tag_nexts_sent(lines, IPHONE, EDGE)), 1)
        self.assertEqual(interop._announced([30.0]), 0, "a send after the edge is no announcement")
        self.assertEqual(interop._tag_nexts_sent(lines, PHONE, EDGE + 900), [])

    def test_a_miss_records_the_refusals_and_both_ends_view(self) -> None:
        phone = mock.Mock()
        phone.state.return_value = {"metrics": {"bleAdvertWritesByEvent": {"TAG_NEXT_INELIGIBLE": 3, "TAG_NEXT_ANNOUNCED": 9}}}
        phone.advert.return_value = {"links": [{"nodeId": IPHONE, "proven": True, "tagAware": False, "blinded": True}]}
        ios = mock.Mock(node_id=IPHONE)
        ios.command.return_value = {"capabilities": "1c015f"}
        ios.advert.return_value = {"gatt": {"doorbell": 3}}
        record = interop._tag_next_round(phone, [], ios, EDGE, {"TAG_NEXT_INELIGIBLE": 1})
        self.assertEqual(record["refusedPhoneWide"]["TAG_NEXT_INELIGIBLE"], 2)
        self.assertEqual((record["phoneLinks"], record["link"]), (1, {"proven": True, "tagAware": False, "blinded": True}))
        self.assertEqual(record["iphoneHelloDerived"], "1c315f")


class AsFoundAdvertTest(unittest.TestCase):
    """`IPhoneAdvert` with `as_found`, as `iphone-blind-reads` holds the iPhone since run 3a7576: no flip at the start, and the
    build's default back at the end."""

    def setUp(self) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.left = Path(self.directory.name) / "left.json"

    def guard(self, ios: FakeAdvertIPhone) -> interop.IPhoneAdvert:
        return interop.IPhoneAdvert(lambda: ios, want=True, front=lambda: {"opened": "knit"}, left=self.left, as_found=True)

    def test_a_blinding_iphone_is_left_as_it_is_and_cleared_after(self) -> None:
        ios = FakeAdvertIPhone([ios_advert(True, True, True), {"applied": True}])
        with contextlib.redirect_stdout(io.StringIO()), mock.patch.object(interop.time, "sleep"), self.guard(ios):
            self.assertEqual(ios.calls, [{}], "nothing moved at the start")
        self.assertEqual(ios.calls, [{}, {"clear": True}])
        self.assertFalse(self.left.exists())

    def test_a_clear_iphone_ends_the_run_before_anything_moves(self) -> None:
        ios = FakeAdvertIPhone([ios_advert(None, False, False)])
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(RuntimeError), self.guard(ios):
            pass
        self.assertEqual(ios.calls, [{}], "no flip, and nothing to put back")


class ListenerGateLinesTest(unittest.TestCase):
    """bluetoothd's lines for an incoming channel on the iPhone's listener, as run 3a7576 caught them."""

    INDICATION = "Nov 12 16:36:22 bluetoothd[103] <Notice>: Connection Indication PSM:0x00c1 Address: <private>) cid:72"
    REJECTION = (
        "Nov 12 16:36:22 bluetoothd[103] <Notice>: Rejecting connection for PSM:0x00c1 (Could not find a session, endpoint or pipe) "
        "Address: <private>) cid:72"
    )

    def test_a_rejected_channel_is_named_by_its_psm(self) -> None:
        self.assertEqual(len(interop._listener_rejections([self.INDICATION, self.REJECTION], 193)), 1)
        self.assertEqual(interop._listener_rejections([self.REJECTION], 192), [])
        self.assertEqual(interop._listener_accepted([self.INDICATION, self.REJECTION], 193), 0)
        with self.assertRaises(RuntimeError):
            interop._listener_held([self.INDICATION, self.REJECTION], {193})

    def test_an_indication_with_no_rejection_is_accepted(self) -> None:
        other = self.INDICATION.replace("cid:72", "cid:75")
        lines = [self.INDICATION, self.REJECTION, other, "Channel connected callback : sockets : psm 193, cid 75, sock 31"]
        self.assertEqual(interop._listener_accepted(lines, 193), 1)
        self.assertEqual(interop._listener_accepted([self.INDICATION, other, self.REJECTION], 193), 1, "overlapping channels")
        with self.assertRaises(RuntimeError, msg="one rejection is enough to fail the run"):
            interop._listener_held(lines, {193})
        self.assertEqual(interop._listener_held([other], {193}), {"psms": [193], "accepted": 1})
        with self.assertRaises(RuntimeError, msg="every PSM the iPhone listened on is judged"):
            interop._listener_held([other, self.INDICATION, self.REJECTION], {192, 193})
        with self.assertRaises(interop.Inconclusive):
            interop._listener_held([], {193})
        with self.assertRaises(interop.Inconclusive):
            interop._listener_held([other], set())

    def test_every_psm_the_iphone_listened_on_counts(self) -> None:
        entries = [{"ms": 1000, "message": "ble listening on PSM 192"}, {"ms": 5000, "message": "ble listening on PSM 193"}]
        self.assertEqual(interop._listened_on(entries, 2), {193})


class ListenerGateTest(unittest.TestCase):
    """`_listener_gate` with the iPhone, the Pixels and the logs faked: what it decides from the orders it reads."""

    def setUp(self) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.daemon = mock.Mock(path=Path(self.directory.name) / "bluetoothd.log")
        self.daemon.path.write_text("")
        self.knit = FakeKnitLog([])
        self.addCleanup(self.knit.close)
        self.ios = mock.Mock(node_id=IPHONE)
        self.ios.advert.return_value = {"psm": 193}
        self.rotated: list[object] = []

    def phones(self, dials_after: int) -> dict[str, mock.Mock]:
        phones = {"contact": mock.Mock(), "stranger": mock.Mock()}
        phones["contact"].advert.side_effect = lambda: {"peers": [{"peer": IPHONE, "iDial": len(self.rotated) >= dials_after}]}
        phones["stranger"].advert.side_effect = lambda: {"peers": [{"peer": IPHONE, "iDial": False}]}
        return phones

    def gate(self, phones: dict, records: dict, relinked: dict | None = None) -> dict:
        with (
            mock.patch.object(interop, "_phone_rotate", side_effect=lambda phone, wait: self.rotated.append(phone) or {}),
            mock.patch.object(interop, "_relink", return_value=relinked or {"dialer": "phone"}),
            mock.patch.object(interop.time, "sleep"),
        ):
            return interop._listener_gate(self.ios, phones, {"contact": PHONE, "stranger": IPHONE}, self.knit, self.daemon, records, time.time() - 60, 10)

    def test_a_pixel_dial_at_link_up_passes_at_once(self) -> None:
        result = self.gate(self.phones(0), {"contact": [{"dialer": "phone"}], "stranger": []})
        self.assertEqual((result["pixelDialed"], result["rotated"], self.rotated), ("contact", [], []))

    def test_a_relink_after_the_last_rotation_passes(self) -> None:
        result = self.gate(self.phones(3), {"contact": [{"dialer": "iphone"}], "stranger": [{"dialer": "iphone"}]})
        self.assertEqual((result["pixelDialed"], len(self.rotated)), ("contact", 3))

    def test_no_pixel_dial_and_a_rejected_channel_fail(self) -> None:
        with self.assertRaises(RuntimeError):
            self.gate(self.phones(9), {"contact": [], "stranger": []})
        self.daemon.path.write_text(ListenerGateLinesTest.REJECTION + "\n")
        with self.assertRaises(RuntimeError):
            self.gate(self.phones(0), {"contact": [{"dialer": "phone"}], "stranger": []})

    def test_an_unanswered_unpublish_fails_before_anything_else(self) -> None:
        self.knit = FakeKnitLog(["ble heard no answer to 1 unpublishes in 5000 ms, so publishes"])
        self.addCleanup(self.knit.close)
        with self.assertRaises(RuntimeError):
            self.gate(self.phones(0), {"contact": [{"dialer": "phone"}], "stranger": []})

    def test_a_recycled_listener_is_judged_by_what_follows(self) -> None:
        self.knit = FakeKnitLog(["ble heard no answer to 1 unpublishes in 5000 ms, so recycles the peripheral manager"])
        self.addCleanup(self.knit.close)

        def rejected(seconds: float) -> str:
            # bluetoothd's own stamp, `seconds` from the recycle, on the REJECTION line.
            stamp = time.strftime("%b %d %H:%M:%S", time.localtime(time.time() + seconds))
            return stamp + ListenerGateLinesTest.REJECTION[15:] + "\n"

        self.daemon.path.write_text(rejected(-60))
        result = self.gate(self.phones(0), {"contact": [{"dialer": "phone"}], "stranger": []})
        self.assertEqual(result["pixelDialed"], "contact", "the old listener's rejection is not the recycled one's")
        self.daemon.path.write_text(rejected(-60) + rejected(5))
        with self.assertRaises(RuntimeError, msg="a recycle that left the listener dead still fails"):
            self.gate(self.phones(0), {"contact": [{"dialer": "phone"}], "stranger": []})

    def test_bluetoothds_lines_are_kept_from_a_second_on(self) -> None:
        lines = ["Nov 12 16:36:21 bluetoothd[103] a", "Nov 12 16:36:22 bluetoothd[103] b", "no stamp", "Nov 12 16:37:00 bluetoothd[103] c"]
        at = int(time.mktime(time.strptime("2026 Nov 12 16:36:22", "%Y %b %d %H:%M:%S")) * 1000) + 400
        self.assertEqual([line[-1] for line in interop._from_second(lines, at)], ["b", "c"])

    def test_a_pixels_own_dial_is_found_by_the_order(self) -> None:
        self.assertEqual(interop._pixel_dialed({"contact": [{"dialer": "iphone"}], "stranger": [{"dialer": "phone"}]}), "stranger")
        self.assertIsNone(interop._pixel_dialed({"contact": [{"dialer": "iphone"}]}))


class BlindingAdvertsTest(unittest.TestCase):
    """`ClearAdverts` with `blind`, as `iphone-blind-reads` holds both its phones."""

    def test_a_clear_phone_blinds_for_the_run_and_a_blinding_one_is_left_alone(self) -> None:
        clear = FakeAdvertPhone("p3", [advert(False, False), {"applied": True}, {"applied": True}])
        blinding = FakeAdvertPhone("p9", [advert(None, True)])
        with contextlib.redirect_stdout(io.StringIO()), mock.patch.object(interop.time, "sleep"), interop.ClearAdverts([clear, blinding], blind=True):
            pass
        self.assertEqual(clear.calls, [{}, {"blind": True}, {"blind": False}])
        self.assertEqual(blinding.calls, [{}])

    def test_the_run_holds_its_own_iphone_switch(self) -> None:
        self.assertIn("iphone-blind-reads", interop.BLINDING_RUNS)
        self.assertNotIn("iphone-blind-reads", interop.IPHONE_LEGACY_RUNS)


class GroupPhotoRegisteredTest(unittest.TestCase):
    """`iphone-group-photo` is a command: parsed, dispatched without knit-peer, and held clear as every id-judging run."""

    def test_it_dispatches_without_a_peer_and_holds_the_iphone_clear(self) -> None:
        self.assertIn("iphone-group-photo", interop.IPHONE_LEGACY_RUNS)
        self.assertNotIn("iphone-group-photo", interop.BLINDING_RUNS)
        self.assertIn("scripts/interop.py iphone-group-photo", interop.__doc__ or "")
        with mock.patch.object(interop, "iphone_group_photo", return_value=3) as scenario, mock.patch.object(interop, "PEER", Path("/nowhere/knit-peer")):
            self.assertEqual(interop.dispatch(argparse.Namespace(command="iphone-group-photo")), 3)
        scenario.assert_called_once()

    def test_its_defaults(self) -> None:
        arguments = interop.parse_arguments(["iphone-group-photo", "--device", "p9"])
        self.assertEqual(
            (arguments.command, arguments.device, arguments.set_wait, arguments.skip_phone_photo, arguments.relaunch, arguments.udid),
            ("iphone-group-photo", "p9", 900, False, False, None),
        )
        self.assertFalse(arguments.keep_blind)
        self.assertEqual([phone.serial for phone in interop.driven_phones(arguments)], ["p9"])

    def test_its_flags(self) -> None:
        arguments = interop.parse_arguments(
            ["--keep-blind", "iphone-group-photo", "--device", "p9", "--relaunch", "--set-wait", "120", "--udid", "u1", "--host", ""]
        )
        self.assertEqual((arguments.relaunch, arguments.set_wait, arguments.udid, arguments.host, arguments.keep_blind), (True, 120, "u1", "", True))
        skipped = interop.parse_arguments(["iphone-group-photo", "--device", "p9", "--skip-phone-photo"])
        self.assertEqual((skipped.skip_phone_photo, skipped.relaunch), (True, False))

    def test_a_relaunch_needs_the_phones_half_and_a_run_needs_a_phone(self) -> None:
        for argv, says in (
            (["iphone-group-photo", "--device", "p9", "--relaunch", "--skip-phone-photo"], "--relaunch needs the phone's half"),
            (["iphone-group-photo"], "--device"),
        ):
            with self.subTest(argv=argv), contextlib.redirect_stderr(io.StringIO()) as errors, self.assertRaises(SystemExit):
                interop.parse_arguments(argv)
            self.assertIn(says, errors.getvalue())


OLD_PHOTO = "0" * 64
OURS = "a1" * 32
THEIRS = "b2" * 32


def photo_line(photo: str, sender: str, **fields: object) -> dict:
    """A group photo's status line as a thread lists it."""
    return {"id": f"gphoto:{GROUP}:{photo}", "from": sender, "body": "", **fields}


class GroupPhotoJudgementTest(unittest.TestCase):
    """What `iphone-group-photo` makes of the `groups`, `group-photo` and `messages` replies and Android's STATE."""

    def group(self, decided: str | None, shown: str | None) -> dict:
        return {"id": GROUP, "members": [IPHONE, PHONE], "departed": [], "photoHash": decided, "photoShownHash": shown}

    def test_a_photo_settles_once_decided_and_shown(self) -> None:
        self.assertEqual(interop._group_photo_settled(self.group(OURS, OURS), OURS), {"photoHash": OURS})
        for decided, shown in ((OURS, None), (OURS, OLD_PHOTO), (None, None), (THEIRS, THEIRS)):
            with self.subTest(decided=decided, shown=shown):
                self.assertIsNone(interop._group_photo_settled(self.group(decided, shown), OURS))
                with self.assertRaisesRegex(RuntimeError, "decides"):
                    interop._group_photo_shows(self.group(decided, shown), OURS)

    def test_the_setters_reply_decides_and_shows_at_once(self) -> None:
        self.assertEqual(interop._group_photo_set({"ok": True, **self.group(OURS, OURS)}, GROUP, OURS), {"photoHash": OURS})
        with self.assertRaisesRegex(RuntimeError, "refused the photo: a group we left"):
            interop._group_photo_set({"ok": False, "error": "a group we left ... is not set"}, GROUP, OURS)
        with self.assertRaisesRegex(RuntimeError, "not g-"):
            interop._group_photo_set({"ok": True, **self.group(OURS, OURS), "id": "g-other"}, GROUP, OURS)
        with self.assertRaisesRegex(RuntimeError, "shows None"):
            interop._group_photo_set({"ok": True, **self.group(OURS, None)}, GROUP, OURS)

    def test_one_new_line_credited_to_the_setter_passes_on_either_platform(self) -> None:
        before = {f"gphoto:{GROUP}:{OLD_PHOTO}"}
        older = photo_line(OLD_PHOTO, PHONE)
        for line in (photo_line(OURS, IPHONE), photo_line(OURS, IPHONE, kind=5), photo_line(OURS, IPHONE, kind="group_photo")):
            with self.subTest(line=line):
                rows = [{"id": "m1", "from": PHONE, "body": "hi", "kind": 0}, older, line, photo_line(THEIRS, PHONE) | {"id": f"gphoto:g-other:{THEIRS}"}]
                self.assertEqual(interop._one_photo_line(rows, GROUP, OURS, IPHONE, before), {"line": f"gphoto:{GROUP}:{OURS}", "from": IPHONE})

    def test_any_other_new_lines_fail(self) -> None:
        before: set[str] = set()
        cases = (
            ([], "0 new photo lines"),
            ([photo_line(OURS, IPHONE), photo_line(THEIRS, IPHONE)], "2 new photo lines"),
            ([photo_line(THEIRS, IPHONE)], "not the photo's"),
            ([photo_line(OURS, PHONE)], f"credited to {PHONE}"),
            ([photo_line(OURS, IPHONE, kind=4)], "of kind 4"),
            ([photo_line(OURS, IPHONE, body="Interop")], "has a body"),
        )
        for rows, says in cases:
            with self.subTest(says=says), self.assertRaisesRegex(RuntimeError, says):
                interop._one_photo_line(rows, GROUP, OURS, IPHONE, before)
        # A line the thread held before the set is not this one's.
        with self.assertRaisesRegex(RuntimeError, "0 new photo lines"):
            interop._one_photo_line([photo_line(OURS, IPHONE)], GROUP, OURS, IPHONE, {f"gphoto:{GROUP}:{OURS}"})

    def test_the_setter_writes_no_line(self) -> None:
        before = {f"gphoto:{GROUP}:{OLD_PHOTO}"}
        self.assertEqual(interop._no_photo_line([photo_line(OLD_PHOTO, PHONE), {"id": "m1", "body": "hi"}], GROUP, before), {})
        with self.assertRaisesRegex(RuntimeError, "the setter wrote"):
            interop._no_photo_line([photo_line(OLD_PHOTO, PHONE), photo_line(OURS, IPHONE)], GROUP, before)

    def test_the_line_is_found_by_its_photo(self) -> None:
        rows = [photo_line(OLD_PHOTO, PHONE), photo_line(OURS, IPHONE)]
        self.assertEqual(interop._photo_line(rows, GROUP, OURS), {"line": f"gphoto:{GROUP}:{OURS}", "from": IPHONE})
        self.assertIsNone(interop._photo_line(rows, GROUP, THEIRS))
        self.assertEqual(interop._photo_line_ids(rows + [{"id": "m1"}, {"body": "no id"}], GROUP), {f"gphoto:{GROUP}:{OLD_PHOTO}", f"gphoto:{GROUP}:{OURS}"})

    def test_a_new_decision_is_one_the_run_did_not_make(self) -> None:
        old = {OURS}
        self.assertIsNone(interop._new_decided_photo(self.group(OURS, OURS), old))
        self.assertIsNone(interop._new_decided_photo(self.group(None, None), old))
        self.assertEqual(interop._new_decided_photo(self.group(THEIRS, OURS), old), {"photoHash": THEIRS, "shownAtSight": False})
        self.assertEqual(interop._new_decided_photo(self.group(THEIRS, THEIRS), old), {"photoHash": THEIRS, "shownAtSight": True})

    def test_a_relaunch_keeps_the_decision_and_says_whether_it_beat_the_bytes(self) -> None:
        reading = interop._relaunch_reading(self.group(THEIRS, OURS), THEIRS, shown_before=False)
        self.assertEqual(reading, {"shownBeforeRelaunch": False, "shownAtRestart": False})
        self.assertEqual(interop._relaunch_beat_the_bytes(reading), {"decidedNotShown": True})
        landed = interop._relaunch_reading(self.group(THEIRS, THEIRS), THEIRS, shown_before=True)
        with self.assertRaises(interop.Inconclusive):
            interop._relaunch_beat_the_bytes(landed)
        with self.assertRaisesRegex(RuntimeError, "decides"):
            interop._relaunch_reading(self.group(OURS, OURS), THEIRS, shown_before=False)
        with self.assertRaisesRegex(RuntimeError, "though it showed"):
            interop._relaunch_reading(self.group(THEIRS, OURS), THEIRS, shown_before=True)

    def test_a_post_waiting_for_a_key_is_not_sent(self) -> None:
        self.assertEqual(interop._posted({"ok": True, "id": "m9", "pendingKey": False}), {"id": "m9"})
        with self.assertRaisesRegex(RuntimeError, "waiting for a key"):
            interop._posted({"ok": True, "id": "m9", "pendingKey": True})
        with self.assertRaisesRegex(RuntimeError, "not in that group"):
            interop._posted({"ok": False, "error": "not in that group"})


@unittest.skipUnless(importlib.util.find_spec("PIL"), "the noise picture needs Pillow")
class GroupPhotoPictureTest(unittest.TestCase):
    def test_it_is_a_256_pixel_jpeg_under_the_ceiling_and_fresh_each_seed(self) -> None:
        from PIL import Image  # noqa: PLC0415 - only this test needs it

        picture = interop._group_photo_jpeg("test-group-photo")
        self.assertEqual(picture[:2], b"\xff\xd8")
        self.assertLessEqual(len(picture), interop.FACE_CEILING)
        self.assertEqual(Image.open(io.BytesIO(picture)).size, (256, 256))
        self.assertEqual(picture, interop._group_photo_jpeg("test-group-photo"))
        self.assertNotEqual(picture, interop._group_photo_jpeg("test-group-photo-2"))


class FakeGroupPhotoIPhone:
    """The iPhone's bridge as `iphone-group-photo` drives it: one group of two, its decided and shown photos, and its
    thread. A `group-photo` decides and shows its JPEG's hash at once, and tells each of `on_set`."""

    def __init__(self, decided: str | None = OLD_PHOTO) -> None:
        self.node_id = IPHONE
        self.decided = decided
        self.shown = decided
        self.rows: list[dict] = [{"id": "m1", "from": PHONE, "body": "hi", "kind": 0}]
        self.on_set: list = []

    def fields(self) -> dict:
        return {"id": GROUP, "members": [IPHONE, PHONE], "departed": [], "left": False, "photoHash": self.decided, "photoShownHash": self.shown}

    def command(self, timeout: float = 10, **command: str) -> dict:
        if command["cmd"] == "group-photo":
            self.decided = self.shown = hashlib.sha256(base64.b64decode(command["jpeg"])).hexdigest()
            for hear in self.on_set:
                hear(self.decided)
            return {"reply": "group-photo", "ok": True, **self.fields()}
        if command["cmd"] == "groups":
            return {"reply": "groups", "ok": True, "groups": [self.fields()]}
        if command["cmd"] == "messages":
            return {"reply": "messages", "ok": True, "messages": list(self.rows)}
        raise AssertionError(command)


class FakeGroupPhotoPhone:
    """The phone's STATE for the group, which names no kind, and its Bluetooth log, which holds a whole receive line for
    each photo in `pulled`."""

    def __init__(self) -> None:
        self.serial = "fake"
        self.rows: list[dict] = [{"id": "m2", "from": IPHONE, "body": "hi"}, photo_line(OLD_PHOTO, IPHONE)]
        self.pulled: list[str] = []

    def state(self, conversation: str | None = None, limit: int = 20) -> dict:
        return {"self": {"nodeId": PHONE}, "conversation": conversation, "messages": list(self.rows)}

    def shell(self, command: str, timeout: float = 30) -> str:
        tag = command.split("-s ", 1)[1].split(":", 1)[0]
        return "".join(f"10-25 14:03:07.123  4321  4400 D {tag}: rx AVATAR/{photo} 41000B in 900ms ← {IPHONE}\n" for photo in self.pulled)

    def decides_from_iphone(self, photo: str) -> None:
        """The iPhone's `groupupdate` lands: a line credited to it, then the bytes pulled whole."""
        self.rows.append(photo_line(photo, IPHONE))
        self.pulled.append(photo)


class GroupPhotoHalvesTest(unittest.TestCase):
    """Each half of `iphone-group-photo` against fakes: which steps it runs, and how each comes out."""

    def setUp(self) -> None:
        for patch in (mock.patch.object(interop.time, "sleep"), contextlib.redirect_stdout(io.StringIO())):
            patch.__enter__()
            self.addCleanup(patch.__exit__, None, None, None)
        self.ios = FakeGroupPhotoIPhone()
        self.phone = FakeGroupPhotoPhone()
        self.run = interop.Run()

    def verdicts(self) -> dict[str, bool | None]:
        return {result["step"]: result["ok"] for result in self.run.results}

    def iphone_sets(self) -> str:
        with mock.patch.object(interop, "_group_photo_jpeg", return_value=b"\xff\xd8 a photo"):
            return interop._iphone_sets_group_photo(self.run, self.ios, self.phone, GROUP, "n0")

    def test_the_iphone_sets_and_the_phone_decides_it(self) -> None:
        self.ios.on_set.append(self.phone.decides_from_iphone)
        photo = self.iphone_sets()
        self.assertEqual(photo, hashlib.sha256(b"\xff\xd8 a photo").hexdigest())
        self.assertEqual(
            self.verdicts(),
            {
                "iphone-sets-photo": True,
                "iphone-shows-its-photo": True,
                "iphone-photo-decided-on-phone": True,
                "iphone-photo-bytes-on-phone": True,
                "iphone-photo-one-line-on-phone": True,
                "iphone-writes-no-line": True,
            },
        )

    def test_a_setter_that_writes_its_own_line_fails_that_step_alone(self) -> None:
        self.ios.on_set += [self.phone.decides_from_iphone, lambda photo: self.ios.rows.append(photo_line(photo, IPHONE, kind=5))]
        self.iphone_sets()
        self.assertEqual(self.run.failed, 1)
        self.assertIs(self.verdicts()["iphone-writes-no-line"], False)

    def test_a_phone_that_never_decides_fails_and_the_rest_still_runs(self) -> None:
        with mock.patch.object(interop, "poll", side_effect=TimeoutError("timed out")):
            self.iphone_sets()
        verdicts = self.verdicts()
        self.assertEqual((verdicts["iphone-photo-decided-on-phone"], verdicts["iphone-photo-one-line-on-phone"]), (False, False))
        self.assertIs(verdicts["iphone-writes-no-line"], True)

    def phone_sets(self, *, relaunch: bool, set_wait: float = 60, person=None, restart=None, relinked=None) -> int:
        """Runs the second half and answers how often Knit was relaunched. `person` runs as the phone's group opens,
        standing for whoever sets its photo there, `restart` as Knit restarts, and `relinked` as the iPhone relinks."""
        arguments = argparse.Namespace(relaunch=relaunch, set_wait=set_wait)

        def then(hook, answer: dict):
            def run(*_: object) -> dict:
                if hook:
                    hook()
                return answer

            return run

        with (
            mock.patch.object(interop, "_open_group_on_phone", side_effect=then(person, {})),
            mock.patch.object(interop, "_iphone_relaunch", side_effect=then(restart, {"seconds": 4.2})) as relaunched,
            mock.patch.object(interop, "_ios_linked", side_effect=then(relinked, {"seconds": 9.0})),
        ):
            interop._phone_sets_group_photo(self.run, self.ios, self.phone, PHONE, GROUP, OURS, arguments)
        return relaunched.call_count

    def phone_decides(self, shown: bool) -> None:
        """Someone sets THEIRS on the phone: its frame reaches the iPhone, which decides it and writes the line, and the
        bytes come with it when `shown`."""
        self.ios.decided = THEIRS
        if shown:
            self.ios.shown = THEIRS
        self.ios.rows.append(photo_line(THEIRS, PHONE, kind=5))

    def bytes_land(self) -> None:
        self.ios.shown = THEIRS

    def test_the_phone_sets_and_the_iphone_shows_it(self) -> None:
        self.assertEqual(self.phone_sets(relaunch=False, person=lambda: self.phone_decides(shown=True)), 0)
        self.assertEqual(
            self.verdicts(),
            {
                "phone-opens-the-group": True,
                "phone-photo-decided-on-iphone": True,
                "phone-photo-shown-on-iphone": True,
                "phone-photo-one-line-on-iphone": True,
                "phone-writes-no-line": True,
            },
        )

    def test_a_photo_decided_and_never_shown_fails(self) -> None:
        with mock.patch.object(interop, "GROUP_PHOTO_WAIT", 0):
            self.phone_sets(relaunch=False, person=lambda: self.phone_decides(shown=False))
        self.assertEqual(self.run.failed, 1)
        self.assertIs(self.verdicts()["phone-photo-shown-on-iphone"], False)

    def test_a_relaunch_before_the_bytes_passes_once_they_land_after_it(self) -> None:
        relaunches = self.phone_sets(relaunch=True, person=lambda: self.phone_decides(shown=False), relinked=self.bytes_land)
        self.assertEqual((relaunches, self.run.failed, self.run.inconclusive), (1, 0, 0))
        self.assertEqual(
            list(self.verdicts()),
            [
                "phone-opens-the-group",
                "phone-photo-decided-on-iphone",
                "iphone-relaunched",
                "relaunch-before-the-bytes",
                "iphone-relinked",
                "phone-photo-shown-on-iphone",
                "phone-photo-one-line-on-iphone",
                "phone-writes-no-line",
            ],
        )
        relaunched = next(result for result in self.run.results if result["step"] == "iphone-relaunched")
        self.assertEqual((relaunched["shownBeforeRelaunch"], relaunched["shownAtRestart"], relaunched["hash"]), (False, False, THEIRS))

    def test_bytes_that_beat_the_relaunch_leave_it_inconclusive(self) -> None:
        self.phone_sets(relaunch=True, person=lambda: self.phone_decides(shown=True))
        self.assertEqual((self.run.failed, self.run.inconclusive), (0, 1))
        self.assertIsNone(self.verdicts()["relaunch-before-the-bytes"])

    def test_a_restart_that_forgets_the_decision_fails(self) -> None:
        def forgets() -> None:
            self.ios.decided = OLD_PHOTO

        with mock.patch.object(interop, "GROUP_PHOTO_WAIT", 0):
            self.phone_sets(relaunch=True, person=lambda: self.phone_decides(shown=False), restart=forgets, relinked=self.bytes_land)
        verdicts = self.verdicts()
        self.assertIs(verdicts["iphone-relaunched"], False)
        self.assertNotIn("relaunch-before-the-bytes", verdicts)

    def test_nobody_setting_a_photo_fails_the_wait_and_ends_the_half(self) -> None:
        self.assertEqual(self.phone_sets(relaunch=True, set_wait=0), 0)
        self.assertEqual(self.verdicts(), {"phone-opens-the-group": True, "phone-photo-decided-on-iphone": False})
        self.assertIn("decided no new photo", self.run.results[-1]["error"])

    def test_a_phone_that_writes_a_line_for_its_own_photo_fails(self) -> None:
        def sets_and_writes() -> None:
            self.phone_decides(shown=True)
            self.phone.rows.append(photo_line(THEIRS, PHONE))

        self.phone_sets(relaunch=False, person=sets_and_writes)
        self.assertEqual(self.run.failed, 1)
        self.assertIs(self.verdicts()["phone-writes-no-line"], False)


def _entry(peer: str, *, session: bool = True, confirmed: bool = False, initiator: bool = False, send_epoch: int = 0) -> dict:
    """One side's ratchet entry for `peer`, as knit-peer's `ratchet` and the phone's `RATCHET` both shape it."""
    return {"peer": peer, "hasSession": session, "confirmed": confirmed, "weAreInitiator": initiator, "sendEpoch": send_epoch}


class RatchetPhone(interop.Phone):
    """An emulator whose `RATCHET` answers `entries` and counts the `HEAL`s it is nudged with; it touches no adb."""

    def __init__(self, entries: list[dict]) -> None:
        super().__init__("emulator-5582")
        self.entries = entries
        self.heals = 0

    def bridge(self, action: str, **extras: str | int | bool) -> dict:
        if action == "HEAL":
            self.heals += 1
            return {}
        assert action == "RATCHET", action
        return {"peers": self.entries}


class RatchetNode:
    """knit-peer answering `ratchet` with `entries`."""

    def __init__(self, entries: list[dict]) -> None:
        self.entries = entries

    def command(self, **command: str) -> dict:
        assert command["cmd"] == "ratchet"
        return {"peers": self.entries}


class FreshPhone(interop.Phone):
    """An emulator that records every shell command, reports no node id until Knit has been opened, then `node`, and
    takes the advert switch at once."""

    def __init__(self, node: str) -> None:
        super().__init__("emulator-5582")
        self.node = node
        self.commands: list[str] = []
        self.adverts: list[dict] = []

    def shell(self, command: str, timeout: float = 30) -> str:
        self.commands.append(command)
        return ""

    def bridge(self, action: str, **extras: str | int | bool) -> dict:
        if action == "STATE":
            opened = any(command.startswith("am start") for command in self.commands)
            return {"self": {"nodeId": self.node}} if opened else {}
        assert action == "ADVERT", action
        self.adverts.append(extras)
        return {"applied": True}


class ContactRequestTest(unittest.TestCase):
    """`contact-request`'s judges (ADR 2026-11.a25p): a fresh emulator, the held answer and the serial guard."""

    def test_only_an_emulator_serial_is_taken(self) -> None:
        self.assertEqual(interop._emulator_only("emulator-5582"), "emulator-5582")
        for serial in ("8B2X1VLQ3", "192.168.1.20:5555", "emulator", "emulator-5582-x"):
            with self.subTest(serial=serial), self.assertRaises(SystemExit):
                interop._emulator_only(serial)

    def test_an_unknown_direction_stops_the_run_before_any_side_moves(self) -> None:
        arguments = argparse.Namespace(device="emulator-5582", directions="peer-adds,sideways")
        with mock.patch.object(interop, "_contact_request_once") as once, self.assertRaisesRegex(SystemExit, "sideways"):
            interop.contact_request(arguments)
        once.assert_not_called()

    def test_the_answer_is_held_while_the_added_side_sealed_nothing_and_the_adder_is_unconfirmed(self) -> None:
        adder = _entry(PHONE, initiator=True)
        added = _entry(IPHONE, confirmed=True)
        self.assertIsNone(interop._answer_held(adder, added))

    def test_every_sign_of_an_answer_or_of_no_intro_is_named(self) -> None:
        held = (_entry(PHONE, initiator=True), _entry(IPHONE, confirmed=True))
        cases = {
            "the adder holds no session": (None, held[1]),
            "the added side opened no intro": (held[0], _entry(IPHONE, session=False)),
            "roles": (_entry(PHONE, initiator=True), _entry(IPHONE, confirmed=True, initiator=True)),
            "sealed under the session": (held[0], _entry(IPHONE, confirmed=True, send_epoch=1)),
            "an answer went": (_entry(PHONE, initiator=True, confirmed=True), held[1]),
        }
        for reason, (adder, added) in cases.items():
            with self.subTest(reason=reason):
                self.assertIn(reason, interop._answer_held(adder, added) or "")

    def test_each_side_posts_in_nearby_and_each_post_is_ticked_before_the_hold(self) -> None:
        """The `quiet-ticks` round (knit-ios #66): the peer's post reaches the emulator and draws its tick, then the
        emulator's reaches the peer and shows received, each a step of its own."""
        posted: list[str] = []
        phone = mock.MagicMock()
        phone.send.side_effect = lambda text: posted.append(text) or {}
        phone.state.side_effect = lambda conversation: {"messages": [{"body": body, "received": True} for body in posted]}
        peer = mock.MagicMock()
        peer.command.side_effect = lambda **kwargs: posted.append(kwargs["text"]) or {"id": "room-1"}
        def wait(match, timeout: float) -> dict:
            lines = (
                {"event": "delivered", "id": "room-1", "body": None, "sentAt": 1, "arrivedAt": 2},
                {"event": "message", "body": posted[-1], "sentAt": 1, "arrivedAt": 2},
            )
            return next(line for line in lines if match(line))

        peer.wait.side_effect = wait
        run = interop.Run()
        with mock.patch("builtins.print"):
            interop._room_ticks_both_ways(phone, peer, run, "peer-adds", converge=1)
        names = [result["step"] for result in run.results]
        self.assertEqual(
            names,
            ["peer-adds-room-peer-to-phone", "peer-adds-room-peer-ticked", "peer-adds-room-phone-to-peer", "peer-adds-room-phone-ticked"],
        )
        self.assertEqual(run.failed, 0)
        self.assertEqual(peer.command.call_args.kwargs["cmd"], "room")

    def test_a_hold_reads_both_sides_and_heals_the_emulator_each_time(self) -> None:
        phone = RatchetPhone([_entry(IPHONE, confirmed=True)])
        peer = RatchetNode([_entry(PHONE, initiator=True)])
        held = interop._hold_answer(adder=peer, added=phone, adder_id=IPHONE, added_id=PHONE, hold=0)
        self.assertEqual(held, {"reads": 1, "heldSeconds": 0})
        self.assertEqual(phone.heals, 1)

    def test_a_hold_fails_on_the_read_that_shows_the_answer(self) -> None:
        phone = RatchetPhone([_entry(IPHONE, initiator=True, confirmed=True)])
        peer = RatchetNode([_entry(PHONE, confirmed=True, send_epoch=1)])
        with self.assertRaisesRegex(RuntimeError, "read 1: the added side sealed"):
            interop._hold_answer(adder=phone, added=peer, adder_id=PHONE, added_id=IPHONE, hold=0)

    def test_only_link_reaches_the_peers_command_line(self) -> None:
        started: list[list[str]] = []

        class Process:
            stdin = io.StringIO()
            stdout = io.StringIO("")

        def popen(command: list[str], **_: object) -> Process:
            started.append(command)
            return Process()

        peer = interop.Peer("android", "p", set(), "info", None, instance="t", only_link={PHONE, IPHONE})
        with (
            mock.patch.object(interop.subprocess, "Popen", popen),
            mock.patch.object(interop.Peer, "wait", return_value={"nodeId": IPHONE}),
            mock.patch("builtins.open", mock.mock_open()),
        ):
            peer.start()
        command = started[0]
        self.assertEqual(command[command.index("--only-link") + 1], ",".join(sorted({PHONE, IPHONE})))

    def test_a_fresh_emulator_is_cleared_granted_opened_and_airs_its_id(self) -> None:
        phone = FreshPhone(PHONE)
        with mock.patch.object(interop.time, "sleep"):
            self.assertEqual(interop._fresh_android(phone), PHONE)
        self.assertEqual(phone.commands[0], f"pm clear {interop.PACKAGE}")
        granted = [command.rsplit(".", 1)[1] for command in phone.commands if command.startswith("pm grant")]
        self.assertEqual(tuple(granted), interop.FRESH_PERMISSIONS)
        opened = [index for index, command in enumerate(phone.commands) if command.startswith("am start")]
        self.assertEqual(len(opened), 1)
        self.assertGreater(opened[0], phone.commands.index(f"pm clear {interop.PACKAGE}"))
        self.assertEqual(phone.adverts, [{"blind": False}])


class PqTest(unittest.TestCase):
    """`pq`'s judges and walk (the `pqxdh` contract's interop run): the root's kind, the counters, the v4 form, the drops
    it allows, and the restart from `--no-pq` to `--pq`."""

    def test_the_parser_runs_both_orders_unless_one_is_named(self) -> None:
        arguments = interop.parse_arguments(["pq", "--device", "8B2X1VLQ3"])
        self.assertEqual((arguments.command, arguments.order, arguments.pin_timeout), ("pq", "both", 1200))
        arguments = interop.parse_arguments(["pq", "--device", "8B2X1VLQ3", "--order", "peer-dials", "--pin-timeout", "60"])
        self.assertEqual((arguments.order, arguments.pin_timeout), ("peer-dials", 60))
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            interop.parse_arguments(["pq", "--device", "8B2X1VLQ3", "--order", "sideways"])

    def test_a_root_is_judged_by_its_flags_when_there_are_any_and_by_the_counters(self) -> None:
        none = {"node": None, "phone": None}
        self.assertIsNone(interop._pq_root_kind(none, {"node": 0, "phone": 0}, want_pq=False))
        self.assertIsNone(interop._pq_root_kind(none, {"node": 1, "phone": 1}, want_pq=True))
        self.assertIsNone(interop._pq_root_kind({"node": True, "phone": None}, {"node": 1, "phone": 2}, want_pq=True))
        cases = {
            "pqRoots moved": (none, {"node": 0, "phone": 1}, False),
            "wanted both": (none, {"node": 1, "phone": 0}, True),
            "phone flags": ({"node": True, "phone": False}, {"node": 1, "phone": 1}, True),
            "node flags": ({"node": True, "phone": None}, {"node": 0, "phone": 0}, False),
        }
        for reason, (flags, roots, want_pq) in cases.items():
            with self.subTest(reason=reason):
                self.assertIn(reason, interop._pq_root_kind(flags, roots, want_pq) or "")

    def test_a_flag_is_read_only_when_the_entry_carries_a_boolean(self) -> None:
        self.assertIsNone(interop._pq_flag(_entry(PHONE)))
        self.assertIsNone(interop._pq_flag({**_entry(PHONE), "pq": {"on": True}}))
        self.assertTrue(interop._pq_flag({**_entry(PHONE), "pq": True}))

    def test_the_counters_pass_with_roots_on_both_and_no_refusal(self) -> None:
        before = interop._pq_counts({"pqRoots": 2, "pqKeysPinned": 1, "other": 9})
        self.assertEqual(before, {"pqRoots": 2, "pqKeysPinned": 1, "pqPinRefused": 0, "pqDowngradeRefused": 0})
        moved = interop._pq_deltas({**before, "pqRoots": 3, "pqKeysPinned": 2}, before)
        self.assertEqual(interop._pq_judged(moved, moved, reasked=False, rerooted=True)["node"]["pqRoots"], 1)
        with self.assertRaisesRegex(RuntimeError, "node pqRoots did not move"):
            interop._pq_judged({**moved, "pqRoots": 0}, moved, reasked=False, rerooted=True)
        with self.assertRaisesRegex(RuntimeError, "phone pqDowngradeRefused \\+1"):
            interop._pq_judged(moved, {**moved, "pqDowngradeRefused": 1}, reasked=False, rerooted=True)

    def test_one_refused_reset_passes_on_the_phone_once_the_re_ask_went_and_the_re_root_confirmed(self) -> None:
        moved = {"pqRoots": 1, "pqKeysPinned": 1, "pqPinRefused": 0, "pqDowngradeRefused": 0}
        refused = {**moved, "pqDowngradeRefused": 1}
        self.assertEqual(interop._pq_judged(moved, refused, reasked=True, rerooted=True)["phone"], refused)
        for reasked, rerooted in ((False, True), (True, False)):
            with self.subTest(reasked=reasked, rerooted=rerooted), self.assertRaisesRegex(RuntimeError, "phone pqDowngradeRefused"):
                interop._pq_judged(moved, refused, reasked=reasked, rerooted=rerooted)
        with self.assertRaisesRegex(RuntimeError, "phone pqDowngradeRefused \\+2"):
            interop._pq_judged(moved, {**moved, "pqDowngradeRefused": 2}, reasked=True, rerooted=True)
        with self.assertRaisesRegex(RuntimeError, "node pqDowngradeRefused \\+1"):
            interop._pq_judged(refused, moved, reasked=True, rerooted=True)
        with self.assertRaisesRegex(RuntimeError, "phone pqPinRefused \\+1"):
            interop._pq_judged(moved, {**refused, "pqPinRefused": 1}, reasked=True, rerooted=True)

    def test_the_first_runs_counters_and_drops_now_pass(self) -> None:
        # The first interop run, its two orders: the phone refused knit-peer's classical reset once each, knit-peer re-asked
        # and the re-root confirmed (`interop-pq.log`, `interop-peer.log`).
        node = {"pqRoots": 1, "pqKeysPinned": 0, "pqPinRefused": 0, "pqDowngradeRefused": 0}
        phone = {"pqRoots": 1, "pqKeysPinned": 1, "pqPinRefused": 0, "pqDowngradeRefused": 1}
        self.assertTrue(interop._pq_judged(node, phone, reasked=True, rerooted=True))
        for downgrades in (3, 1):
            drops = {"RATCHET_NO_SESSION": 4, "RATCHET_DOWNGRADE_REFUSED": downgrades}
            self.assertEqual(interop._pq_drops_judged({}, drops, refused_reset=True)["phone"], drops)

    def test_the_classical_half_moves_no_counter(self) -> None:
        start = {"node": interop._pq_counts({}), "phone": interop._pq_counts({"pqKeysPinned": 4})}
        self.assertEqual(interop._pq_still(start, start), {})
        with self.assertRaisesRegex(RuntimeError, "phone.pqKeysPinned"):
            interop._pq_still({**start, "phone": {**start["phone"], "pqKeysPinned": 5}}, start)

    def test_the_re_roots_init_is_a_v4_dm_from_the_phone_to_the_node(self) -> None:
        def chat(frame_id: str, v: int, sender: str = PHONE, to: str = IPHONE, **extra: object) -> dict:
            return {"id": frame_id, "type": "chat", "from": sender, "to": to, "v": v, "groupForm": False, "wrappedTo": [], **extra}

        trigger = chat("trigger", 3)
        self.assertIsNone(interop._pq_init_form([trigger, {"id": "p", "type": "profile"}], PHONE, IPHONE), "a v3 DM is no init")
        others = [chat("theirs", 4, sender=IPHONE, to=PHONE), chat("elsewhere", 4, to=HASH), chat("group", 4, groupForm=True)]
        self.assertIsNone(interop._pq_init_form(others, PHONE, IPHONE))
        self.assertEqual(interop._pq_init_form([trigger, *others, chat("init", 4)], PHONE, IPHONE), {"id": "init", "v": 4})

    def test_only_the_restarted_nodes_failed_opens_and_duplicates_are_allowed(self) -> None:
        grown = interop._grown_drops({"ratchetNoSession": 3, "ratchetDuplicate": 1}, {"ratchetNoSession": 1, "ratchetDuplicate": 1})
        self.assertEqual(grown, {"ratchetNoSession": 2})
        node = {"ratchetNoSession": 2, "ratchetAeadFail": 1, "ratchetDuplicate": 4}
        self.assertEqual(interop._pq_drops_judged(node, {"RATCHET_DUPLICATE": 1}, refused_reset=False)["node"], node)
        with self.assertRaisesRegex(RuntimeError, "node.ratchetDowngradeRefused"):
            interop._pq_drops_judged({"ratchetDowngradeRefused": 1}, {}, refused_reset=True)
        with self.assertRaisesRegex(RuntimeError, "phone.RATCHET_NO_SESSION"):
            interop._pq_drops_judged({}, {"RATCHET_NO_SESSION": 1}, refused_reset=False)

    def test_a_refused_reset_allows_the_phones_drops_it_causes_within_their_bounds(self) -> None:
        bounds = interop.PQ_REFUSED_RESET_DROPS
        self.assertEqual(interop._pq_drops_judged({}, dict(bounds), refused_reset=True)["phone"], bounds)
        for key, bound in bounds.items():
            with self.subTest(key=key), self.assertRaisesRegex(RuntimeError, f"phone.{key}"):
                interop._pq_drops_judged({}, {key: bound + 1}, refused_reset=True)
        with self.assertRaisesRegex(RuntimeError, "phone.RATCHET_AEAD_FAIL"):
            interop._pq_drops_judged({}, {"RATCHET_AEAD_FAIL": 1}, refused_reset=True)

    def test_the_phone_pin_names_the_peer_when_its_log_still_holds_the_line(self) -> None:
        phone = mock.MagicMock()
        with (
            mock.patch.object(interop, "_phone_metrics", return_value={"pqKeysPinned": 1}),
            mock.patch.object(interop, "_phone_lines", return_value=[f"{interop.PQ_PIN_LINE}{IPHONE} at version 1"]) as lines,
        ):
            pinned = interop._phone_pq_pinned(phone, IPHONE, {"pqKeysPinned": 0})
        self.assertEqual(pinned, {"pqKeysPinned": 1, "logged": f"{interop.PQ_PIN_LINE}{IPHONE} at version 1"})
        self.assertEqual(lines.call_args.args[1], "MeshManager")
        with mock.patch.object(interop, "_phone_metrics", return_value={"pqKeysPinned": 1}):
            self.assertIsNone(interop._phone_pq_pinned(phone, IPHONE, {"pqKeysPinned": 1}))

    def test_the_restart_passes_no_pq_then_pq_on_the_same_instance(self) -> None:
        started: list[list[str]] = []

        class Process:
            stdin = io.StringIO()
            stdout = io.StringIO("")

            def poll(self) -> int:
                return 0

        def popen(command: list[str], **_: object) -> Process:
            started.append(command)
            return Process()

        peer = interop.Peer("android", "p", set(), "info", None, instance="t", pq=False)
        with (
            mock.patch.object(interop.subprocess, "Popen", popen),
            mock.patch.object(interop.Peer, "wait", return_value={"nodeId": IPHONE}),
            mock.patch("builtins.open", mock.mock_open()),
        ):
            peer.start()
            peer.stop()
            peer.pq = True
            peer.start()
        self.assertEqual([("--no-pq" in command, "--pq" in command) for command in started], [(True, False), (False, True)])
        self.assertEqual([command[command.index("--instance") + 1] for command in started], ["t", "t"])

    def test_an_order_runs_its_steps_in_turn_and_restarts_the_peer_with_pq(self) -> None:
        peer = mock.MagicMock()
        peer.node_id = IPHONE
        peer.pq = False
        restarted_with: list[bool] = []
        peer.start.side_effect = lambda: restarted_with.append(peer.pq)
        peer.command.return_value = {"id": "m1"}
        phone = mock.MagicMock()
        phone.bridge.return_value = {}
        fine = mock.MagicMock(return_value={})
        patches = {
            name: fine
            for name in (
                "link_up", "_who_dialed", "_converges", "_pulls_settle", "_timed", "_arrival", "_delivered", "_pq_agreement", "_pq_waking",
                "_pq_init_arrived", "_ratchet_form", "_phone_sends", "poll",
            )
        }
        patches |= {
            "_ios_photo": mock.MagicMock(return_value={"id": "m2", "attachmentHash": HASH}),
            "_stage_photo": mock.MagicMock(return_value="/data/x.jpg"),
            "_noise_jpeg": mock.MagicMock(return_value=b"jpeg"),
            "_phone_metrics": mock.MagicMock(return_value={"pqRoots": 0}),
            "_ratchet_drops": mock.MagicMock(return_value={}),
            "_phone_ratchet_drops": mock.MagicMock(return_value={}),
            "_pq_judged": fine,
        }
        run = interop.Run()
        with contextlib.ExitStack() as stack:
            for name, value in patches.items():
                stack.enter_context(mock.patch.object(interop, name, value))
            stack.enter_context(mock.patch("builtins.print"))
            reads = interop._pq_order(run, peer, phone, PHONE, "n", "phone-dials", 1)
        names = [result["step"].removeprefix("phone-dials-") for result in run.results]
        self.assertEqual(
            names,
            [
                "link", "who-dialed", "custody-converges", "photo-pulls-settle", "prekeys-pinned", "classical-dm-phone-to-node",
                "classical-dm-node-to-phone-delivered", "classical-dm-node-to-phone-shown", "classical-root-agreed",
                "classical-counters-still", "restart-with-pq", "custody-converges-after-restart", "photo-pulls-settle-after-restart",
                "node-pins-the-phone-prekey-again", "phone-pins-pqkeys", "node-pins-pqkeys", "trigger-dm-arrives", "reroot-init-is-v4",
                "pq-root-agreed", "dm-node-to-phone-delivered", "dm-node-to-phone-shown", "dm-node-sealed-with-the-ratchet",
                "dm-phone-to-node", "photo-node-sent", "photo-node-to-phone", "photo-node-to-phone-bytes", "photo-node-sealed-with-the-ratchet",
                "photo-phone-to-node", "pq-root-holds", "pq-counters", "ratchet-drops",
            ],
        )
        self.assertEqual(run.failed, 0)
        self.assertEqual(restarted_with, [True])
        self.assertEqual(list(reads), ["start", "before-restart", "after-restart", "end"])
        # Right after the restart, knit-peer accepts the phone again, before it waits for any pin.
        commands = [call.kwargs for call in peer.command.call_args_list]
        accepts = [index for index, command in enumerate(commands) if command == {"cmd": "accept", "conv": PHONE}]
        self.assertEqual(len(accepts), 3, "the classical half's, the restart's and the post-quantum half's")
        # knit-peer's post-restart counters are read before it relinks: the restart's accept comes after that status.
        statuses = [index for index, command in enumerate(commands) if command == {"cmd": "status"}]
        self.assertLess(statuses[2], accepts[1], "the after-restart read precedes the restart's accept")

    def test_the_run_links_knit_peer_with_the_phone_alone(self) -> None:
        phone = mock.MagicMock()
        phone.state.return_value = {"self": {"nodeId": PHONE}}
        built: list[dict] = []
        arguments = argparse.Namespace(
            device="d", order="phone-dials", radio_profile="android", peer_log="info", rssi_floor=-100, pin_timeout=1
        )

        def peer(*_: object, **kwargs: object) -> mock.MagicMock:
            built.append(kwargs)
            return mock.MagicMock()

        with (
            mock.patch.object(interop, "Phone", return_value=phone),
            mock.patch.object(interop, "others_in_range", return_value=set()),
            mock.patch.object(interop, "keygen", return_value=IPHONE),
            mock.patch.object(interop, "Peer", side_effect=peer),
            mock.patch.object(interop, "_pq_order", return_value={}),
            mock.patch("builtins.print"),
        ):
            interop.pq(arguments)
        self.assertEqual([kwargs.get("only_link") for kwargs in built], [{PHONE}])



class LinkLinesPhone(FakePhone):
    """A phone whose logcat holds `messages` and whose `ADVERT` read answers `advert_reply`, for the peer-dials oracle."""

    def __init__(self, messages: list[str], advert_reply: dict | None) -> None:
        super().__init__(messages)
        self.advert_reply = advert_reply

    def advert(self, **_: bool) -> dict | None:
        return self.advert_reply

    def shell(self, command: str, timeout: float = 30) -> str:
        if command.startswith("date "):
            return "10-25 14:03:07.000\n"
        return super().shell(command, timeout) if "logcat" in command else ""


class PqPeerDialsTest(unittest.TestCase):
    """`pq`'s peer-dials order, as the Android owner's recipe for the third run has it: knit-peer `--blind`, the phone's
    advert clear for the order and put back after, the link judged on the phone's side, and a full controller's stop."""

    def arguments(self, order: str) -> argparse.Namespace:
        return argparse.Namespace(device="d", order=order, radio_profile="android", peer_log="info", rssi_floor=-100, pin_timeout=1)

    def run_pq(self, order: str, phone: mock.MagicMock, walk=None) -> tuple[int, list[dict], str]:
        built: list[dict] = []

        def peer(*_: object, **kwargs: object) -> mock.MagicMock:
            built.append(kwargs)
            return mock.MagicMock()

        out = io.StringIO()
        with (
            mock.patch.object(interop, "Phone", return_value=phone),
            mock.patch.object(interop, "others_in_range", return_value=set()),
            mock.patch.object(interop, "keygen", return_value=IPHONE),
            mock.patch.object(interop, "Peer", side_effect=peer),
            mock.patch.object(interop, "_pq_order", side_effect=walk or (lambda *_, **__: {})),
            mock.patch.object(interop.time, "sleep"),
            contextlib.redirect_stdout(out),
        ):
            failed = interop.pq(self.arguments(order))
        return failed, built, out.getvalue()

    def phone(self) -> mock.MagicMock:
        phone = mock.MagicMock()
        phone.serial = "d"
        phone.state.return_value = {"self": {"nodeId": PHONE}}
        phone.shell.return_value = "10-25 14:03:07.000\n"
        phone.advert.side_effect = lambda **extras: (
            {"applied": True, "blinding": False, "form": "clear", "psm": 197}
            if extras
            else {**advert(None, True), "psm": 211, "links": [{"nodeId": "x", "dialedByMe": True}]}
        )
        return phone

    def test_peer_dials_starts_knit_peer_blind_and_phone_dials_does_not(self) -> None:
        _, built, _ = self.run_pq("peer-dials", self.phone())
        self.assertEqual([(kwargs["blind"], kwargs["only_link"]) for kwargs in built], [(True, {PHONE})])
        _, built, _ = self.run_pq("phone-dials", self.phone())
        self.assertEqual([kwargs["blind"] for kwargs in built], [False])

    def test_the_peer_passes_blind_to_knit_peer(self) -> None:
        started: list[list[str]] = []

        class Process:
            stdin = io.StringIO()
            stdout = io.StringIO("")

            def poll(self) -> int:
                return 0

        def popen(command: list[str], **_: object) -> Process:
            started.append(command)
            return Process()

        with (
            mock.patch.object(interop.subprocess, "Popen", popen),
            mock.patch.object(interop.Peer, "wait", return_value={"nodeId": IPHONE}),
            mock.patch("builtins.open", mock.mock_open()),
        ):
            for blind in (True, False):
                interop.Peer("android", "p", set(), "info", None, instance="t", pq=True, blind=blind, only_link={PHONE}).start()
        seen = [("--blind" in command, "--pq" in command, PHONE in command) for command in started]
        self.assertEqual(seen, [(True, True, True), (False, True, True)])

    def test_the_advert_is_read_then_cleared_then_restored(self) -> None:
        phone = self.phone()
        failed, _, out = self.run_pq("peer-dials", phone)
        self.assertEqual(failed, 0)
        self.assertEqual([call.kwargs for call in phone.advert.call_args_list], [{}, {"blind": False}, {"clear": True}])
        found = next(json.loads(line) for line in out.splitlines() if '"advert": "found"' in line)
        self.assertEqual((found["form"], found["psm"], found["links"]), ("tag", 211, [{"nodeId": "x", "dialedByMe": True}]))
        # phone-dials leaves the switch to the run's guard, as it did when it passed.
        phone = self.phone()
        self.run_pq("phone-dials", phone)
        phone.advert.assert_not_called()

    def test_the_advert_is_restored_when_the_order_fails(self) -> None:
        phone = self.phone()

        def blows_up(*_: object, **__: object) -> dict:
            raise RuntimeError("a step blew up")

        with self.assertRaises(RuntimeError):
            self.run_pq("peer-dials", phone, blows_up)
        self.assertEqual([call.kwargs for call in phone.advert.call_args_list][-1], {"clear": True})

    def test_an_advert_that_never_goes_clear_is_still_restored(self) -> None:
        phone = self.phone()
        stuck = {"applied": False, "why": "timeout", "blinding": True, "form": "tag"}
        phone.advert.side_effect = lambda **extras: stuck if extras else advert(None, True)
        with self.assertRaises(RuntimeError):
            self.run_pq("peer-dials", phone)
        self.assertEqual([call.kwargs for call in phone.advert.call_args_list], [{}, {"blind": False}, {"blind": False}, {"clear": True}])

    def test_a_refused_13_stops_the_run_and_names_it(self) -> None:
        run = interop.Run()
        phone = LinkLinesPhone(
            [f"bt refused client {IPHONE} (proof=no-nonce)", "bt advert refused 13, retry in 2000ms", "bt state links=[] psm=197"], None
        )
        with contextlib.redirect_stdout(io.StringIO()) as out, self.assertRaises(interop.PqStop) as stop:
            interop._pq_no_link(run, phone, IPHONE, "", "peer-dials")
        self.assertIn("controller full", str(stop.exception))
        self.assertEqual((run.failed, run.results[-1]["step"]), (1, "peer-dials-advert-not-refused-13"))
        printed = json.loads(out.getvalue().splitlines()[0])
        self.assertEqual(printed["lines"], [f"bt refused client {IPHONE} (proof=no-nonce)"])
        # A Coded set's refusal, another status, or a line before the order began does not stop it.
        others = ["bt coded advert refused 13, retry in 2000ms", "bt advert refused 12, retry in 2000ms"]
        for lines, since in ((others, ""), (["bt advert refused 13, retry in 1000ms"], "10-25 15:00:00.000")):
            with contextlib.redirect_stdout(io.StringIO()):
                interop._pq_no_link(interop.Run(), LinkLinesPhone(lines, None), IPHONE, since, "peer-dials")

    def test_the_stop_ends_the_run_and_restores_the_advert(self) -> None:
        phone = self.phone()

        def full(*arguments: object, **_: object) -> dict:
            if arguments[5] == "peer-dials":
                raise interop.PqStop("the phone's advert was refused with status 13")
            return {}

        _, built, out = self.run_pq("both", phone, full)
        self.assertEqual([kwargs["blind"] for kwargs in built], [False, True], "phone-dials ran; peer-dials stopped")
        self.assertEqual([call.kwargs for call in phone.advert.call_args_list][-1], {"clear": True})
        self.assertIn("status 13", json.loads(out.splitlines()[-1])["stopped"])

    def test_the_oracle_needs_the_admit_line_and_the_phone_not_the_dialer(self) -> None:
        admit = f"bt accepted client {IPHONE} (Admit, proven=true)"
        listed = {"links": [{"nodeId": IPHONE, "dialedByMe": False}]}
        self.assertIsNotNone(interop._pq_admitted(LinkLinesPhone([admit], listed), IPHONE, ""))
        self.assertIsNone(interop._pq_admitted(LinkLinesPhone([admit], {"links": []}), IPHONE, ""))
        self.assertIsNone(interop._pq_admitted(LinkLinesPhone([], listed), IPHONE, ""))
        self.assertIsNone(interop._pq_admitted(LinkLinesPhone([admit], {"links": [{"nodeId": IPHONE, "dialedByMe": True}]}), IPHONE, ""))
        self.assertIsNone(interop._pq_admitted(LinkLinesPhone([f"bt accepted client {IPHONE} (Replace, x)"], listed), IPHONE, ""))
        # An admit logged before the link's wait began is an earlier link's.
        self.assertIsNone(interop._pq_admitted(LinkLinesPhone([admit], listed), IPHONE, "10-25 14:03:08.000"))

    def test_knit_peer_must_sight_the_psm_the_phone_names(self) -> None:
        peer = mock.MagicMock()
        peer.command.return_value = {"sightings": [{"peer": PHONE, "psm": 211, "flags": 0}]}
        with mock.patch.object(interop.time, "sleep"), self.assertRaises(RuntimeError) as error:
            interop._pq_sighted_psm(peer, PHONE, 197, timeout=0)
        self.assertIn("211", str(error.exception))
        peer.command.return_value = {"sightings": [{"peer": PHONE, "psm": 197, "flags": 0}]}
        self.assertEqual(interop._pq_sighted_psm(peer, PHONE, 197, timeout=0)["sightedPsm"], 197)

    def test_the_dials_knit_peer_made_are_printed_with_their_channels(self) -> None:
        peer = mock.MagicMock()
        peer.log_since.return_value = [
            f"link dialing {PHONE} on ch3", "link ch3 timed out", "link ch31 timed out", f"link dialing {IPHONE} on ch4", "bluez dial ch3 failed: x"
        ]
        dials = interop._pq_dials(peer, PHONE, 0)
        self.assertEqual(dials, {"dials": [f"link dialing {PHONE} on ch3"], "about": ["link ch3 timed out", "bluez dial ch3 failed: x"]})

    def test_a_peer_dials_link_heals_the_phone_before_it_waits(self) -> None:
        peer = mock.MagicMock()
        peer.node_id = IPHONE
        peer.log_since.return_value = []
        phone = LinkLinesPhone([], {"psm": 197, "form": "clear", "links": []})
        events: list[str] = []
        phone.bridge = lambda action, **_: events.append(action) or {}
        run = interop.Run()
        with (
            mock.patch.object(interop, "_pq_sighted_psm", return_value={}),
            mock.patch.object(interop, "link_up", side_effect=lambda *_: events.append("link_up") or {"up": True}),
            mock.patch.object(interop, "_pq_link_oracle", return_value={"admitted": "x"}),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            interop._pq_peer_link(run, peer, phone, PHONE, "peer-dials", "")
        self.assertEqual(events, ["HEAL", "link_up"])
        self.assertEqual([result["step"] for result in run.results], ["peer-dials-sights-the-phone-psm", "peer-dials-link"])
        self.assertEqual(run.failed, 0)

class PqTrialsTest(unittest.TestCase):
    """The `pqxdh` device trials T4 to T7 (`pq-iphone`, `pq-legacy`, `pq-lock`, `pq-reinstall`): their command lines,
    the judges they share, the Pixel's log lines they read, and each walk's steps in turn."""

    PEER = "a7peer7knitpeer7knitpeer7a"

    def test_the_phased_trials_need_a_phase_and_t4s_after_needs_its_launch(self) -> None:
        arguments = interop.parse_arguments(["pq-iphone", "--device", "p7", "--phase", "before", "--host", "127.0.0.1"])
        self.assertEqual((arguments.phase, arguments.host, arguments.pin_timeout, arguments.converge_timeout), ("before", "127.0.0.1", 1200, 900))
        arguments = interop.parse_arguments(["pq-iphone", "--device", "p7", "--phase", "after", "--launched-at", "1733400000000"])
        self.assertEqual(arguments.launched_at, 1733400000000)
        self.assertIsNone(interop.parse_arguments(["pq-reinstall", "--device", "p7", "--phase", "after"]).launched_at)
        for argv in (["pq-iphone", "--device", "p7"], ["pq-iphone", "--device", "p7", "--phase", "after"], ["pq-reinstall", "--device", "p7", "--phase", "now"]):
            with self.subTest(argv=argv), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                interop.parse_arguments(argv)

    def test_legacy_and_lock_take_the_iphone_and_their_own_knobs(self) -> None:
        legacy = interop.parse_arguments(["pq-legacy", "--device", "p7", "--host", "127.0.0.1"])
        self.assertEqual((legacy.relay_wait, legacy.host, legacy.radio_profile), (0, "127.0.0.1", "android"))
        lock = interop.parse_arguments(["pq-lock", "--device", "p7"])
        self.assertEqual((lock.forges, lock.pin_timeout, lock.settle), ("classical-reset,classical-init,drop-pq-bit,forge-pqkeys", 1200, 300))
        self.assertEqual(interop.parse_arguments(["pq-lock", "--device", "p7", "--forges", "forge-pqkeys"]).forges, "forge-pqkeys")
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            interop.parse_arguments(["pq-lock", "--device", "p7", "--forges", "classical-init,lie"])

    def test_the_usage_names_every_trial(self) -> None:
        for name in ("pq-iphone", "pq-legacy", "pq-lock", "pq-reinstall"):
            self.assertIn(f"scripts/interop.py {name} ", interop.__doc__ or "")

    def test_only_the_pair_runs_leave_the_pixels_adverts_alone(self) -> None:
        def kept(*argv: str) -> bool:
            return interop._adverts_kept(interop.parse_arguments(list(argv)))

        self.assertTrue(kept("pq-iphone", "--device", "p7", "--phase", "before"))
        self.assertTrue(kept("pq-reinstall", "--device", "p7", "--phase", "before"))
        self.assertFalse(kept("pq-lock", "--device", "p7"))
        self.assertFalse(kept("pq-legacy", "--device", "p7"))
        self.assertTrue(kept("--keep-blind", "pq-lock", "--device", "p7"))
        # None of them is one the iPhone's advert guard holds, which would ask usbmuxd for the iPhone.
        for name in ("pq-iphone", "pq-legacy", "pq-lock", "pq-reinstall"):
            self.assertNotIn(name, interop.IPHONE_LEGACY_RUNS)

    def test_the_pixels_pqkeys_lines_are_read_with_their_epoch(self) -> None:
        log = "\n".join([
            "--------- beginning of main",
            f"1733400010.250  812  900 I MeshManager: pinned post-quantum keys of {IPHONE} at version 1733400001000",
            f"1733400020.500  812  900 I MeshManager: post-quantum keys of {PHONE} now at version 5",
            f"1733400030.750  812  900 I MeshManager: post-quantum keys of {IPHONE} now at version 1733400025000",
            f"1733400031.000  812  900 W MeshManager: drop pqkeys abcdefgh from {IPHONE}: another identity key than the one pinned",
            "not a line",
        ])
        messages = interop._epoch_messages(log)
        self.assertEqual(messages[0][0], 1733400010.25)
        taken = interop._pq_key_versions(messages, IPHONE)
        self.assertEqual(
            taken,
            [{"at": 1733400010.25, "version": 1733400001000, "firstPin": True}, {"at": 1733400030.75, "version": 1733400025000, "firstPin": False}],
        )
        reroot = interop.PQ_REROOT_LINE.match(f"re-rooting the session with {IPHONE} post-quantum (its pqkeys pinned)")
        self.assertEqual(reroot and (reroot["node"], reroot["why"]), (IPHONE, "its pqkeys pinned"))

    def test_t7_wants_a_newer_version_under_the_pin(self) -> None:
        def take(version: int, first: bool = False) -> dict:
            return {"at": 1.0, "version": version, "firstPin": first}

        self.assertIsNone(interop._pq_newer([], 100, 50))
        self.assertEqual(interop._pq_newer([take(101)], 100, 50)["version"], 101)
        self.assertEqual(interop._pq_newer([take(60)], None, 50)["above"], 50, "with no old version, the before phase's clock")
        with self.assertRaisesRegex(RuntimeError, "not above 100"):
            interop._pq_newer([take(100)], 100, 50)
        with self.assertRaisesRegex(RuntimeError, "pin was gone"):
            interop._pq_newer([take(200, first=True)], 100, 50)
        self.assertIn("unchanged", interop._pq_same_pin({"pqRoots": 1, "pqPinRefused": 0, "pqKeysPinned": 0})["mlDsaKey"])
        with self.assertRaisesRegex(RuntimeError, "pqPinRefused"):
            interop._pq_same_pin({"pqPinRefused": 1})

    def test_the_counters_move_as_named_and_nothing_else(self) -> None:
        zero = interop._pq_counts({})
        moved = {"phone": {**zero, "pqPinRefused": 1}, "iphone": {**zero, "pqPinRefused": 2}, "node": zero}
        grew = {"phone": ("pqPinRefused",), "iphone": ("pqPinRefused",)}
        self.assertEqual(interop._pq_moves(moved, grew), moved)
        self.assertIsNone(interop._pq_moved({**moved, "iphone": zero}, grew), "a poll waits for the iPhone")
        with self.assertRaisesRegex(RuntimeError, "iphone pqPinRefused did not move"):
            interop._pq_moves({**moved, "iphone": zero}, grew)
        with self.assertRaisesRegex(RuntimeError, r"node pqRoots \+1"):
            interop._pq_moved({**moved, "node": {**zero, "pqRoots": 1}}, grew)
        self.assertEqual(interop._pq_moves({"node": zero}, {}), {"node": zero})

    def test_the_counters_poll_gives_the_final_verdict_when_time_runs_out(self) -> None:
        zero = interop._pq_counts({})
        with (
            mock.patch.object(interop, "_pq_waking", side_effect=lambda _phone, check, _timeout: check() or (_ for _ in ()).throw(TimeoutError())),
            self.assertRaisesRegex(RuntimeError, "phone pqDowngradeRefused did not move"),
        ):
            interop._pq_moves_within(lambda: {"phone": zero}, {"phone": ("pqDowngradeRefused",)}, 1, mock.MagicMock())

    def test_the_phones_floor_is_shut_only_by_this_runs_reset_inside_six_hours(self) -> None:
        now = 100 * 3600.0
        self.assertIsNone(interop._pq_floor_shut(None, now))
        self.assertIsNone(interop._pq_floor_shut({"by": "classical-init-phone", "at": now - 6 * 3600}, now))
        self.assertEqual(
            interop._pq_floor_shut({"by": "classical-init-phone", "at": now - 60}, now), {"floorShutBy": "classical-init-phone", "agoSeconds": 60})

    def test_t6_runs_the_flagged_reset_before_the_unflagged_init(self) -> None:
        self.assertLess(interop.PQ_FORGES.index("classical-reset"), interop.PQ_FORGES.index("classical-init"))

    def test_a_verdict_can_allow_a_key_on_some_sides_without_asking_for_it(self) -> None:
        deltas = {"phone": {"pqRoots": 1, "pqPinRefused": 0}, "iphone": {"pqRoots": 1}}
        self.assertEqual(interop._pq_without(deltas, "pqRoots", ("phone",)), {"phone": {"pqPinRefused": 0}, "iphone": {"pqRoots": 1}})

    def test_no_v4_frame_to_or_from_a_legacy_node(self) -> None:
        frames = [
            {"id": "a", "type": "chat", "from": PHONE, "to": self.PEER, "v": 3},
            {"id": "b", "type": "chat", "from": self.PEER, "to": IPHONE, "v": 2},
            {"id": "c", "type": "chat", "from": PHONE, "to": IPHONE, "v": 4},
            {"id": "p", "type": "profile", "from": PHONE},
        ]
        self.assertEqual(interop._no_v4_frames(frames, self.PEER), {"chats": 2})
        with self.assertRaisesRegex(RuntimeError, "'d'"):
            interop._no_v4_frames([*frames, {"id": "d", "type": "chat", "from": self.PEER, "to": PHONE, "v": 4}], self.PEER)

    def test_the_pq_bit_is_read_from_each_pinned_profile(self) -> None:
        node = mock.MagicMock()
        node.command.return_value = {"peers": [{"peer": PHONE, "capabilities": "1103fff"}, {"peer": IPHONE, "capabilities": "1015f"}]}
        self.assertEqual(interop._pq_bits(node, {PHONE: True, IPHONE: False}), {"capPq": {PHONE: True, IPHONE: False}})
        with self.assertRaisesRegex(RuntimeError, "CAP_PQ"):
            interop._pq_bits(node, {IPHONE: True})
        with self.assertRaisesRegex(RuntimeError, "CAP_PQ"):
            interop._pq_bits(node, {self.PEER: False})

    def test_the_iphone_answers_the_android_reads_the_oracles_make(self) -> None:
        ios = mock.MagicMock()
        ios.node_id = IPHONE
        ios.command.side_effect = lambda **fields: {
            "ratchet": {"peers": [{"peer": PHONE}]},
            "status": {"pqRoots": 2},
            "messages": {"messages": [{"body": "hi"}]},
            "dm": {"ok": True, "id": "m1"},
        }[fields["cmd"]]
        view = interop.IPhoneAsPhone(ios)
        self.assertEqual(view.bridge("RATCHET"), {"peers": [{"peer": PHONE}]})
        self.assertEqual(interop._pq_counts(interop._phone_metrics(view))["pqRoots"], 2)
        self.assertTrue(interop._has(view.state(PHONE), "hi"))
        self.assertEqual(view.send("hello", PHONE)["status"], "ok")
        interop._phone_sends(view, "hello", PHONE)
        with self.assertRaises(RuntimeError):
            view.bridge("HEAL")

    def test_the_build_is_told_by_its_counters(self) -> None:
        self.assertEqual(interop._pq_build({"capabilities": "15f"}, post_quantum=False)["postQuantum"], False)
        self.assertEqual(interop._pq_build({"pqRoots": 0}, post_quantum=True)["postQuantum"], True)
        with self.assertRaisesRegex(RuntimeError, "carries pqRoots"):
            interop._pq_build({"pqRoots": 0}, post_quantum=False)
        with self.assertRaisesRegex(RuntimeError, "lacks pqRoots"):
            interop._pq_build({}, post_quantum=True)

    def test_a_before_phase_is_kept_and_only_its_own_run_reads_it(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "sub" / "state.json"
            interop._pq_phase_save(path, {"run": "pq-iphone", "phase": "before", "rootHash": "r"})
            self.assertEqual(interop._pq_phase_load(path, "pq-iphone")["rootHash"], "r")
            with self.assertRaises(SystemExit):
                interop._pq_phase_load(path, "pq-reinstall")
            with self.assertRaises(SystemExit):
                interop._pq_phase_load(Path(folder) / "missing.json", "pq-iphone")

    def test_the_relay_oracle_is_inconclusive_without_a_wait(self) -> None:
        with self.assertRaises(interop.Inconclusive):
            interop._pq_relay_wait(mock.MagicMock(), mock.MagicMock(), IPHONE, 0)

    def test_the_relay_oracle_needs_a_checked_frame(self) -> None:
        peer = mock.MagicMock()
        peer.command.side_effect = lambda **fields: (
            {"pqKeysChecked": 3, "router": {"relayed": 10}} if fields["cmd"] == "status" else {"links": [{"peer": PHONE}, {"peer": IPHONE}]}
        )
        with mock.patch.object(interop, "_phone_pq_key_versions", return_value=[{"at": 5.0, "version": 9, "firstPin": False}]):
            self.assertIsNone(interop._pq_relay_seen(peer, mock.MagicMock(), IPHONE, 3, 10, 1.0))
            seen = interop._pq_relay_seen(peer, mock.MagicMock(), IPHONE, 2, 7, 1.0)
        self.assertEqual(seen, {"nodeChecked": 1, "routerRelayed": 3, "nodeLinks": sorted([PHONE, IPHONE]), "phoneTook": {"at": 5.0, "version": 9, "firstPin": False}})

    def walk(self, function, patches: dict, *arguments: object) -> tuple[interop.Run, object]:
        """Runs a trial's walk with every helper that touches a side answering as `patches` say, and the rest fine."""
        fine = mock.MagicMock(return_value={"rootHash": "r2"})
        names = (
            "link_up", "_converges", "_pulls_settle", "_timed", "_arrival", "_delivered", "_pq_agreement", "_ratchet_agreement", "_pq_waking",
            "_pq_init_seen", "_ratchet_form", "_phone_sends", "poll", "_pq_moves", "_pq_moves_within", "_pq_bits", "_no_v4_frames",
            "_pq_sides_drops", "_pq_no_downgrade_drops", "_pq_build", "_same_node", "_pq_same_pin", "_ios_photo", "_stage_photo",
        )
        every = {name: fine for name in names}
        every |= {
            "_noise_jpeg": mock.MagicMock(return_value=b"jpeg"),
            "_phone_metrics": mock.MagicMock(return_value={}),
            "_ratchet_drops": mock.MagicMock(return_value={}),
            "_phone_ratchet_drops": mock.MagicMock(return_value={}),
            "_pq_phase_save": mock.MagicMock(return_value="/tmp/state.json"),
            "_phone_pq_key_versions": mock.MagicMock(return_value=[{"at": 2.0, "version": 7, "firstPin": False}]),
            "_pq_peer_capabilities": mock.MagicMock(return_value="1103fff"),
            "_has": mock.MagicMock(return_value=False),
        }
        every |= patches
        run = interop.Run()
        with contextlib.ExitStack() as stack:
            for name, value in every.items():
                stack.enter_context(mock.patch.object(interop, name, value))
            stack.enter_context(mock.patch.object(interop.time, "sleep"))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            result = function(run, *arguments)
        return run, result

    def sides(self) -> tuple[mock.MagicMock, mock.MagicMock, mock.MagicMock]:
        ios = mock.MagicMock()
        ios.node_id = IPHONE
        ios.command.return_value = {"ok": True, "id": "m1", "ids": ["f1"], "peers": []}
        phone = mock.MagicMock()
        phone.bridge.return_value = {"allIds": ["f1"]}
        phone.state.return_value = {}
        peer = mock.MagicMock()
        peer.node_id = self.PEER
        peer.command.return_value = {"ok": True, "id": "f1", "signedBytes": 9000, "written": 2, "frames": []}
        return ios, phone, peer

    def test_t4_before_checks_the_old_build_and_keeps_the_root(self) -> None:
        ios, phone, _ = self.sides()
        run, summary = self.walk(interop._pq_iphone_before, {}, ios, phone, PHONE, "n", Path("/tmp/state.json"))
        self.assertEqual(
            [result["step"] for result in run.results],
            [
                "before-iphone-runs-a-pre-pq-build", "before-pair-agrees", "before-dm-to-iphone", "before-dm-from-iphone-delivered",
                "before-dm-from-iphone-shown", "before-root-holds", "before-state-kept",
            ],
        )
        self.assertEqual((run.failed, summary["rootHash"], summary["state"]), (0, "r2", "/tmp/state.json"))
        self.assertEqual(list(summary["counters"]), ["start", "end"])

    def test_t4_after_pins_both_ways_then_re_roots_then_crosses(self) -> None:
        ios, phone, _ = self.sides()
        before = {"iphone": IPHONE, "at": 1000, "rootHash": "r1", "counters": {"phone": interop._pq_counts({})}}
        run, summary = self.walk(interop._pq_iphone_after, {}, ios, phone, PHONE, "n", before, 1733400000000, 1, 1)
        self.assertEqual(
            [result["step"] for result in run.results],
            [
                "after-same-iphone", "after-iphone-runs-post-quantum", "after-phone-pins-iphone-pqkeys", "after-iphone-pins-pqkeys",
                "after-pq-root-agreed", "after-reroot-init-is-v4", "after-dm-to-iphone", "after-dm-from-iphone-delivered",
                "after-dm-from-iphone-shown", "after-photo-iphone-sent", "after-photo-iphone-to-phone", "after-photo-iphone-to-phone-bytes",
                "after-photo-phone-sent", "after-photo-phone-to-iphone", "after-pq-root-holds", "after-pq-counters", "after-ratchet-drops",
            ],
        )
        self.assertEqual(run.failed, 0)
        self.assertEqual((summary["rootBefore"], summary["rootAfter"], summary["launchedAt"]), ("r1", "r2", 1733400000000))
        self.assertIsNone(summary["bytes"]["pqkeys"])
        self.assertIn("not observable", summary["bytes"]["note"])

    def test_t4_after_judges_the_counters_on_both_phones(self) -> None:
        ios, phone, _ = self.sides()
        moves = mock.MagicMock(return_value={})
        before = {"iphone": IPHONE, "at": 1000, "rootHash": "r1", "counters": {"phone": interop._pq_counts({"pqKeysPinned": 3})}}
        self.walk(interop._pq_iphone_after, {"_pq_moves": moves}, ios, phone, PHONE, "n", before, 0, 1, 1)
        deltas, grew = moves.call_args.args
        self.assertEqual(deltas["phone"]["pqKeysPinned"], -3, "the phone's deltas count from the before phase")
        self.assertEqual(grew, {"phone": ("pqKeysPinned", "pqRoots"), "iphone": ("pqKeysPinned", "pqRoots")})

    def test_the_phone_pin_times_the_publish_from_the_iphones_version(self) -> None:
        phone = mock.MagicMock()
        taken = [{"at": 1733400100.0, "version": 1733400040000, "firstPin": True}]
        with (
            mock.patch.object(interop, "_phone_pq_key_versions", return_value=taken),
            mock.patch.object(interop, "_phone_metrics", return_value={"pqKeysPinned": 1}),
        ):
            pinned = interop._phone_pinned_iphone(phone, IPHONE, {"pqKeysPinned": 0}, 0, 1733400000000)
        self.assertEqual((pinned["pinnedSinceLaunchS"], pinned["publishedSinceLaunchS"]), (100.0, 40.0))
        with (
            mock.patch.object(interop, "_phone_pq_key_versions", return_value=[]),
            mock.patch.object(interop, "_phone_metrics", return_value={"pqKeysPinned": 0}),
        ):
            self.assertIsNone(interop._phone_pinned_iphone(phone, IPHONE, {"pqKeysPinned": 0}, 0, None))

    def test_t7_before_is_inconclusive_on_a_wrapped_log_and_still_keeps_its_state(self) -> None:
        ios, phone, _ = self.sides()
        run, summary = self.walk(interop._pq_reinstall_before, {"_phone_pq_key_versions": mock.MagicMock(return_value=[])}, ios, phone, PHONE, Path("/x"))
        self.assertEqual(
            [result["step"] for result in run.results],
            ["before-iphone-runs-post-quantum", "before-pair-agrees", "before-phone-holds-iphone-pqkeys-version", "before-state-kept"],
        )
        self.assertEqual((run.failed, run.inconclusive, summary["pqkeysVersion"]), (0, 1, None))

    def test_t7_after_accepts_the_phone_again_before_it_waits_for_any_key(self) -> None:
        ios, phone, _ = self.sides()
        before = {"iphone": IPHONE, "at": 1000, "rootHash": "r1", "pqkeysVersion": 5, "counters": {"phone": interop._pq_counts({})}}
        run, summary = self.walk(interop._pq_reinstall_after, {}, ios, phone, PHONE, "n", before, None, 1, 1)
        self.assertEqual(
            [result["step"] for result in run.results],
            [
                "after-same-node-id", "after-iphone-runs-post-quantum", "after-iphone-accepts-the-phone-again",
                "after-phone-takes-a-newer-pqkeys", "after-same-pin", "after-iphone-pins-pqkeys", "after-dms-phone-to-iphone",
                "after-dm-iphone-to-phone", "after-pq-root-agreed", "after-converged-dm-to-iphone", "after-converged-dm-from-iphone-delivered",
                "after-converged-dm-from-iphone-shown", "after-pq-root-holds", "after-pq-counters", "after-no-downgrade-drops",
            ],
        )
        self.assertEqual((run.failed, summary["rootAfter"]), (0, "r2"))
        self.assertIn(mock.call(cmd="accept", conv=PHONE), ios.command.call_args_list)

    def test_t5_walks_both_phones_then_the_relay(self) -> None:
        ios, phone, peer = self.sides()
        run, summary = self.walk(interop._pq_legacy_walk, {}, peer, phone, PHONE, ios, "n", 0)
        names = [result["step"] for result in run.results]
        dms = [
            f"{step}" for name in ("phone", "iphone")
            for step in (
                f"dm-{name}-to-node", f"dm-{name}-to-node-classical", f"dm-node-to-{name}-delivered", f"dm-node-to-{name}-shown",
                f"dm-node-to-{name}-classical",
            )
        ]
        self.assertEqual(
            names,
            [
                "link-phone", "link-iphone", "custody-converges", "photo-pulls-settle", "prekeys-pinned-phone", "prekeys-pinned-iphone",
                "node-sees-the-phones-pq-bit", "iphone-sees-no-pq-bit", *dms, "no-v4-to-or-from-node", "classical-root-phone",
                "classical-root-iphone", "no-pq-counter-moves", "ratchet-drops", "node-relays-pqkeys",
            ],
        )
        self.assertEqual((run.failed, run.inconclusive), (0, 1), "no --relay-wait leaves the relay inconclusive")
        self.assertEqual(list(summary["counters"]), ["start", "after-dms", "end"])

    def test_t5_and_t6_link_knit_peer_with_both_phones_and_refuse_neither(self) -> None:
        for function, kwargs, extra in (
            (interop.pq_legacy, {"pq": False}, {"relay_wait": 0}),
            (interop.pq_lock, {"pq": True, "lying": True}, {"forges": "forge-pqkeys", "pin_timeout": 1, "settle": 1}),
        ):
            with self.subTest(function=function.__name__):
                ios, phone, _ = self.sides()
                phone.state.return_value = {"self": {"nodeId": PHONE}}
                built: list[dict] = []
                peer = mock.MagicMock()
                peer.command.return_value = {"ok": True}

                def make(*arguments: object, peer=peer, built=built, **options: object) -> mock.MagicMock:
                    built.append({"refuse": arguments[2], **options})
                    return peer

                arguments = argparse.Namespace(
                    device="d", udid=None, host="127.0.0.1", radio_profile="android", peer_log="info", rssi_floor=-100, **extra
                )
                with (
                    mock.patch.object(interop, "Phone", return_value=phone),
                    mock.patch.object(interop, "IPhone", return_value=ios),
                    mock.patch.object(interop, "others_in_range", return_value={IPHONE, "zzother"}),
                    mock.patch.object(interop, "keygen", return_value=self.PEER) as keygen,
                    mock.patch.object(interop, "Peer", side_effect=make),
                    mock.patch.object(interop, "_pq_legacy_walk", return_value={}),
                    mock.patch.object(interop, "_pq_lock_walk", return_value={}),
                    contextlib.redirect_stdout(io.StringIO()),
                ):
                    function(arguments)
                self.assertEqual(built[0]["only_link"], {PHONE, IPHONE})
                self.assertEqual(built[0]["refuse"], {"zzother"})
                self.assertEqual({key: built[0][key] for key in kwargs}, kwargs)
                self.assertEqual(keygen.call_args.args[1], "phone-dials")
                ios.stop.assert_called_once()
                peer.stop.assert_called_once()
                if function is interop.pq_lock:
                    self.assertIn(mock.call(cmd="pad-profile", clear=True, timeout=20), peer.command.call_args_list)

    def test_t6_builds_the_lock_then_runs_each_forge_and_clears_it(self) -> None:
        ios, phone, peer = self.sides()
        run, summary = self.walk(interop._pq_lock_walk, {}, peer, phone, PHONE, ios, "n", list(interop.PQ_FORGES), 1, 1)
        names = [result["step"] for result in run.results]
        lock = [
            "link-phone", "link-iphone", "custody-converges", "photo-pulls-settle", "prekeys-pinned-phone", "prekeys-pinned-iphone",
            "node-pins-both-pqkeys", "opener-node-to-phone-shown", "answer-phone-to-node", "opener-node-to-iphone-shown",
            "answer-iphone-to-node", "phone-pins-node-pqkeys", "iphone-pins-node-pqkeys", "pq-root-phone", "pq-root-iphone",
        ]
        self.assertEqual(names[: len(lock)], lock)

        def trip(label: str) -> list[str]:
            return [f"{label}-dm-to-node", f"{label}-dm-from-node-delivered", f"{label}-dm-from-node-shown"]

        def holds(label: str) -> list[str]:
            return [step for name in ("phone", "iphone") for step in (f"{label}-pq-root-{name}-holds", *trip(f"{label}-{name}"))]

        forges = [
            step for name in ("phone", "iphone") for step in (
                f"classical-reset-{name}-forged", f"classical-reset-{name}-refused-counted",
                *([f"classical-reset-{name}-phone-names-the-refusal"] if name == "phone" else []), f"classical-reset-{name}-v4-reset-or-floored",
                f"classical-reset-{name}-dm-not-shown", f"classical-reset-{name}-cleared", *trip(f"after-classical-reset-{name}-{name}"),
            )
        ]
        forges += [
            step for name in ("phone", "iphone") for step in (
                f"classical-init-{name}-forged", f"classical-init-{name}-counters", f"classical-init-{name}-new-pq-root",
                f"classical-init-{name}-dm-shown", f"classical-init-{name}-cleared", *trip(f"after-classical-init-{name}-{name}"),
            )
        ]
        forges += ["drop-pq-bit-forged", "drop-pq-bit-reaches-phone", "drop-pq-bit-reaches-iphone", "drop-pq-bit-counters", "drop-pq-bit-cleared"]
        forges += holds("after-drop-pq-bit")
        forges += ["forge-pqkeys-forged", "forge-pqkeys-counters", "forge-pqkeys-phone-names-the-refusal", "forge-pqkeys-cleared"]
        forges += holds("after-forge-pqkeys")
        self.assertEqual(names[len(lock):], [*forges, "ratchet-drops"])
        self.assertEqual(run.failed, 0)
        self.assertEqual(
            list(summary["forged"]),
            ["classical-reset-phone", "classical-reset-iphone", "classical-init-phone", "classical-init-iphone", "drop-pq-bit", "forge-pqkeys"],
        )
        self.assertEqual(summary["forged"]["classical-reset-phone"]["outcome"], "v4-reset")
        self.assertEqual(summary["forged"]["forge-pqkeys"]["signedBytes"], 9000)
        commands = [call.kwargs.get("cmd") for call in peer.command.call_args_list]
        self.assertEqual(commands.count("pad-profile"), 6, "each forge cleared")
        resets = [call.kwargs.get("reset") for call in peer.command.call_args_list if call.kwargs.get("cmd") == "classical-init"]
        self.assertEqual(resets, [True, True, None, None], "only the classical-reset forge flags its init")
        # Each forge is set only after the one before it was cleared.
        sets = [index for index, cmd in enumerate(commands) if cmd in interop.PQ_FORGES]
        clears = [index for index, cmd in enumerate(commands) if cmd == "pad-profile"]
        self.assertTrue(all(cleared > forged for forged, cleared in zip(sets, clears, strict=True)))
        self.assertTrue(all(forged > cleared for cleared, forged in zip(clears, sets[1:], strict=False)))

    def test_t6_reads_an_unflagged_init_and_refuses_a_flagged_one(self) -> None:
        ios, phone, peer = self.sides()
        moves = mock.MagicMock(return_value={})
        run, summary = self.walk(
            interop._pq_lock_walk, {"_pq_moves_within": moves}, peer, phone, PHONE, ios, "n", list(interop.PQ_FORGES[:2]), 1, 1)
        grews = [call.args[1] for call in moves.call_args_list]
        self.assertEqual(grews, [
            {"phone": ("pqDowngradeRefused",)},
            {"phone": ("pqDowngradeRefused", "pqRoots"), "node": ("pqRoots",)},
            {"iphone": ("pqDowngradeRefused",)},
            {"iphone": ("pqDowngradeRefused", "pqRoots"), "node": ("pqRoots",)},
            {"phone": ("pqRoots",), "node": ("pqRoots",)},
            {"iphone": ("pqRoots",), "node": ("pqRoots",)},
        ])
        names = [result["step"] for result in run.results]
        self.assertNotIn("classical-init-phone-dm-not-shown", names, "an unflagged init is read, so its DM shows")
        self.assertIn("classical-init-phone-dm-shown", names)
        self.assertIn("classical-reset-iphone-dm-not-shown", names)
        self.assertEqual(run.failed, 0)
        self.assertEqual(summary["forged"]["classical-reset-iphone"]["outcome"], "v4-reset")

    def reset_walk(self, forges: list[str]) -> tuple[interop.Run, object]:
        """`forges` walked with no new root agreed once knit-peer has sent a flagged classical reset."""
        ios, phone, peer = self.sides()
        sent = {"reset": False}

        def command(**kwargs: object) -> dict:
            sent["reset"] = sent["reset"] or bool(kwargs.get("reset"))
            return {"ok": True, "id": "f1", "signedBytes": 9000, "written": 2, "frames": []}

        def agreement(*_arguments: object, **options: object) -> dict:
            if options.get("other_than") and sent["reset"]:
                raise TimeoutError("none")
            return {"rootHash": "r2"}

        peer.command.side_effect = command
        return self.walk(
            interop._pq_lock_walk, {"_pq_agreement": mock.MagicMock(side_effect=agreement)}, peer, phone, PHONE, ios, "n", forges, 1, 1)

    def outcome(self, run: interop.Run, name: str) -> dict:
        return next(result for result in run.results if result["step"] == f"classical-reset-{name}-v4-reset-or-floored")

    def test_t6_passes_a_floored_classical_reset_only_after_this_runs_unflagged_init_shut_the_floor(self) -> None:
        run, summary = self.reset_walk(["classical-init", "classical-reset"])
        for name in ("phone", "iphone"):
            step = self.outcome(run, name)
            self.assertEqual((step["ok"], step["outcome"], step["note"]), (True, "floored", "refused and counted, reset owed (floored)"))
            self.assertEqual(step["floorShutBy"], f"classical-init-{name}")
            self.assertEqual(summary["forged"][f"classical-reset-{name}"]["outcome"], "floored")
        self.assertEqual(run.failed, 0)

    def test_t6_requires_the_v4_reset_when_nothing_in_the_run_shut_the_floor(self) -> None:
        run, _ = self.reset_walk(["classical-reset"])
        step = self.outcome(run, "phone")
        self.assertFalse(step["ok"])
        self.assertIn("nothing in this run shut", step["error"])

    def test_t6_a_flagged_reset_first_needs_and_takes_the_v4_reset(self) -> None:
        ios, phone, peer = self.sides()
        run, summary = self.walk(interop._pq_lock_walk, {}, peer, phone, PHONE, ios, "n", ["classical-reset"], 1, 1)
        self.assertEqual([self.outcome(run, name)["outcome"] for name in ("phone", "iphone")], ["v4-reset", "v4-reset"])
        self.assertEqual(summary["roots"], {"phone": "r2", "iphone": "r2"})


class TopLevelNamesTest(unittest.TestCase):
    """A second `def` of a module-level name silently replaces the first for every caller, as the ratchet's `_counted`
    once replaced the link counter and crashed every `--links` run."""

    def test_no_script_defines_a_top_level_name_twice(self) -> None:
        for script in sorted(Path(interop.__file__).parent.glob("*.py")):
            tree = ast.parse(script.read_text(encoding="utf-8"))
            kinds = (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)
            names = collections.Counter(node.name for node in tree.body if isinstance(node, kinds))
            with self.subTest(script=script.name):
                self.assertEqual({name: count for name, count in names.items() if count > 1}, {})

    def test_doorbell_links_counts_found_links_the_phone_took(self) -> None:
        tally = [
            {"doorbellFound": True, "accepted": None},
            {"doorbellFound": True, "accepted": False},
            {"doorbellFound": False, "accepted": True},
            {"doorbellFound": True, "accepted": True},
        ]
        self.assertEqual(interop._doorbell_links(tally), 2)


if __name__ == "__main__":
    unittest.main()
