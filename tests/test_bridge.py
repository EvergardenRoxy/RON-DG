"""Offline replay through the production bridge loop. No game or device required."""
import json
import sys
import unittest
from contextlib import ExitStack
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import ron_dg_bridge as bridge


class Replay:
    """One simulated tick per row. Capture the actual messages sent before shutdown."""
    def __init__(self, rows):
        self.rows = rows
        self.messages = [[] for _ in rows] + [[]]  # Last bucket: shutdown only.
        self.status = {}
        self.tick = 0
        self.state = dict(hp=100, intensity=0, ev_gas=0, estop=False, session=1)
        self.config = dict(bridge.DEFAULT_CONFIG, estop=False, channel='AB',
                           max_intensity=30, watchdog_sec=3, wave_name='呼吸',
                           events=bridge.normalize_events({'gas': dict(
                               enabled=True, intensity=15, wave='呼吸', duration=5)}))

    def now(self):
        return 1800000000 + self.tick * 0.5

    def is_set(self):
        return self.tick >= len(self.rows)

    def wait(self, seconds):
        if seconds != self.config['poll_sec']:
            raise AssertionError(self.status.get('last_error', 'unexpected retry'))
        self.tick += 1
        if not self.is_set() and self.rows[self.tick].get('reconnect'):
            self.status['force_reconnect'] = True
        return self.is_set()

    def connect(self):
        return 'offline'

    def close(self):
        self.messages[self.tick].append('close')

    def pump(self):
        row = self.rows[self.tick]
        if row.get('resume'):
            self.status['resume_requested'] = True
        if row.get('stop'):
            self.status['stop_requested'] = True
        if row.get('manual'):
            self.status['manual'] = dict(value=20, until=self.now() + 2)
        self.state.update(row.get('state', {}))
        frames = []
        if 'error' in row:
            frames.append(('error', row['error']))
        if row.get('pair'):
            frames.extend([('bind', 'targetId'), ('bind', '200')])
        if row.get('limits'):
            frames.append(('msg', 'strength-0+0+' + row.get('values', '40+60')))
        return [json.dumps(dict(type=kind, clientId='controller', targetId='app', message=msg))
                for kind, msg in frames]

    def send_cmd(self, frame):
        self.messages[self.tick].append(frame['message'].split(':')[0])

    def run(self):
        def read_state(path):
            if self.rows[self.tick].get('missing'):
                return None
            return dict(self.state, ts=self.now() - self.rows[self.tick].get('age', 0))

        with ExitStack() as stack:
            mock = stack.enter_context
            mock(patch('socket.socket', side_effect=AssertionError('network access')))
            mock(patch.object(bridge.os, 'makedirs'))
            mock(patch.multiple(bridge.time, time=self.now, monotonic=self.now, sleep=self.wait))
            mock(patch.multiple(bridge, WSClient=lambda url: self, load_config=lambda: self.config,
                                config_mtime=lambda: 1, read_state=read_state,
                                save_config=lambda *args: None, write_mod_config=lambda *args: None,
                                HISTORY=dict(t0=0, pts=[], last=-1e9, session=''), LOG_RING=[]))
            bridge.run_bridge(self.status, self, verbose=False)
            self.logs = [entry['m'] for entry in bridge.LOG_RING]
        return self.messages[:-1]


PAIR = dict(pair=True, limits=True)
RESUME = dict(resume=True)
ACTIVE = [PAIR, RESUME, dict(state=dict(ev_gas=1)), {}]


class BridgeTest(unittest.TestCase):
    def test_relay_error_rate_limit(self):
        replay = Replay([PAIR] + [{'error': 'A'}] * 17 + [{'error': 'B'}])
        replay.run()
        self.assertEqual([m for m in replay.logs if 'relay error' in m], [
            'relay error: A', 'previous relay error repeated 15 more times',
            'relay error: A', 'relay error: B'])

    def test_snapshot_gap_and_persistent_failure(self):
        with TemporaryDirectory() as folder, patch.object(bridge.time, 'sleep') as wait:
            path = Path(folder) / 'state.json'
            wait.side_effect = lambda _: path.write_text('{"hp":42}')
            self.assertEqual(bridge.read_state(path), {'hp': 42})
            wait.assert_called_once()
            wait.reset_mock(side_effect=True)
            path.write_text('{')
            self.assertIsNone(bridge.read_state(path))
            wait.assert_called_once()

    def assert_quiet(self, ticks):
        for messages in ticks:
            for msg in messages:
                self.assertFalse(msg.startswith('pulse-'), messages)
                if msg.startswith('strength-'):
                    self.assertTrue(msg.endswith('+2+0'), messages)

    def assert_stopped(self, messages):
        for channel in ('1', '2'):
            self.assertIn('strength-' + channel + '+2+0', messages)
            self.assertIn('clear-' + channel, messages)

    def test_transient_pause_resumes_without_replaying_events(self):
        for reason in [dict(state=dict(hp=None)),
                       dict(state=dict(session=2)), dict(state=dict(pawn_epoch=2)),
                       dict(missing=True), dict(age=-1), dict(age=4),
                       dict(limits=True, values='40+0')]:
            with self.subTest(reason=reason):
                recovered = dict(limits=True, state=dict(estop=False, hp=100, intensity=10))
                tx = Replay(ACTIVE + [reason, recovered] + [{}] * 6).run()
                self.assertIn('strength-1+2+6', tx[2])
                self.assertIn('strength-2+2+9', tx[2])
                self.assertIn('pulse-A', tx[1] + tx[2] + tx[3])
                self.assert_stopped(tx[4])
                self.assert_quiet([tx[4]])
                self.assertIn('strength-1+2+4', tx[5])

    def test_death_fades_once_then_respawn_resumes(self):
        tx = Replay(ACTIVE + [dict(state=dict(hp=0))] + [{}] * 5 +
                    [dict(state=dict(hp=100, intensity=10))]).run()
        self.assertIn('strength-1+2+8', tx[4])
        self.assertIn('strength-1+2+4', tx[5])
        self.assert_stopped(tx[6])
        self.assert_quiet(tx[6:10])
        self.assertIn('strength-1+2+4', tx[10])

    def test_stop_interrupts_death_and_beats_resume(self):
        tx = Replay(ACTIVE + [dict(state=dict(hp=0)), dict(stop=True, resume=True),
                              dict(state=dict(hp=100, intensity=20)), {}]).run()
        self.assert_stopped(tx[5])
        self.assert_quiet(tx[5:])

    def test_pair_requires_explicit_resume(self):
        tx = Replay([PAIR, dict(state=dict(intensity=15)), {}, {}, {}]).run()
        self.assert_quiet(tx)

    def test_event_expires_without_disconnect(self):
        tx = Replay(ACTIVE + [{}] * 10).run()
        self.assertIn('strength-1+2+0', tx[12])
        self.assertNotIn('close', sum(tx, []))

    def test_manual_and_death_are_capped(self):
        tx = Replay(ACTIVE + [dict(manual=True), dict(state=dict(hp=0)),
                              dict(state=dict(hp=100), resume=True)]).run()
        self.assertIn('strength-1+2+12', tx[4])
        self.assertIn('strength-1+2+0', tx[6])
        self.assertFalse(any(m.startswith('strength-1') and m != 'strength-1+2+12' for m in tx[5]))

    def test_failed_save_keeps_last_configuration(self):
        with TemporaryDirectory() as folder, patch.object(bridge, 'CONFIG_PATH', str(Path(folder) / 'config.json')):
            self.assertTrue(bridge.load_config()['estop'])
            self.assertEqual(bridge.load_config()['max_intensity'], 73)
            bridge.save_config({'max_intensity': 10})
            with patch.object(bridge.os, 'replace', side_effect=OSError), self.assertRaises(OSError):
                bridge.save_config({'max_intensity': 20})
            self.assertEqual(bridge.load_config()['max_intensity'], 10)

    def test_no_output_without_app_limits(self):
        tx = Replay([dict(pair=True), RESUME, dict(state=dict(intensity=15, ev_gas=1)), {}, {}]).run()
        self.assert_quiet(tx)

    def test_resume_does_not_replay_events_from_stop(self):
        tx = Replay(ACTIVE + [dict(state=dict(estop=True)), dict(state=dict(ev_gas=2)),
                              dict(resume=True, state=dict(estop=False)), {},
                              dict(state=dict(ev_gas=3))]).run()
        self.assert_stopped(tx[4])
        self.assert_quiet(tx[4:6])
        for messages in tx[6:8]:
            self.assertFalse(any(m.startswith('strength-') and not m.endswith('+2+0')
                                 for m in messages), messages)
        self.assertIn('strength-1+2+6', tx[8])

    def test_reconnect_stops_before_close_and_locks_next_pair(self):
        tx = Replay(ACTIVE + [dict(reconnect=True, pair=True, limits=True),
                              dict(state=dict(intensity=15)), {}, {}]).run()
        self.assert_stopped(tx[4][:tx[4].index('close')])
        self.assert_quiet(tx[4:])


if __name__ == '__main__':
    unittest.main()
