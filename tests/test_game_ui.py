"""Exercise the file mailbox without UE4SS or a device."""
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import game_ui


class MailboxTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.ui = game_ui.GameUI(tmp.name, {}, Mock(), Mock())

    def test_replace_retries_only_permission_error_without_rewriting(self):
        path = self.ui.path('tsv')
        with patch.object(Path, 'write_bytes') as write, patch('game_ui.os.replace') as replace:
            replace.side_effect = [PermissionError(), None]
            game_ui.atomic(path, b'new')
            write.assert_called_once_with(b'new')
            self.assertEqual(replace.call_count, 2)
            replace.side_effect = OSError('disk failure')
            with self.assertRaises(OSError):
                game_ui.atomic(path, b'other')
            self.assertEqual(replace.call_count, 3)

    def test_locked_command_runs_once_and_does_not_block_snapshot(self):
        ui = self.ui
        ui.path('cmd').write_text(f'{ui.token}\t1\t100\tstop\t\t1')
        ui.apply = Mock()
        ui.snapshot = Mock()
        with patch.object(Path, 'unlink', side_effect=PermissionError()):
            ui.poll({}, 100)
            ui.apply.assert_called_once_with('stop', '', '1')
        ui.poll({}, 101)
        self.assertEqual(ui.apply.call_count, 1)
        self.assertEqual(ui.snapshot.call_count, 2)
        self.assertFalse(ui.path('cmd').exists())

    def test_bad_command_still_publishes_snapshot(self):
        self.ui.path('cmd').write_bytes(b'bad')
        self.ui.snapshot = Mock()
        self.ui.poll({'ts': 100}, 100)
        self.ui.snapshot.assert_called_once_with({'ts': 100}, 100)
        self.ui.log.assert_called_once()

    def test_manual_rejection_uses_configured_resume_key(self):
        ui = self.ui
        cfg = dict(game_ui.bridge.DEFAULT_CONFIG, ui_lang='zh', hotkeys={'resume':'F8'})
        ui.path('cmd').write_text(f'{ui.token}\t1\t100\tmanual\t\t1')
        with patch.object(game_ui.api, 'status', {'paired': True, 'estop': True}), \
             patch.object(game_ui.bridge, 'load_config', return_value=cfg):
            ui.poll({}, 100)
        ui.log.assert_not_called()
        self.assertIn('按 F8', ui.path('tsv').read_text(encoding='utf-8'))

    def test_busy_chart_does_not_block_ack(self):
        ui = self.ui
        ui.path('cmd').write_text(f'{ui.token}\t1\t100\tpage\tstats\t')
        publish = game_ui.atomic
        def busy(path, data):
            if path == ui.path('chart.png'):
                raise PermissionError()
            publish(path, data)
        with patch.object(game_ui, 'atomic', busy), patch.object(game_ui.api, 'status', {'paired': True}), \
             patch.object(game_ui.bridge, 'load_config', return_value=game_ui.bridge.DEFAULT_CONFIG):
            ui.poll({}, 100)
        self.assertIn('ack\t1\n', ui.path('tsv').read_text(encoding='utf-8'))
        ui.log.assert_called_once()

    def test_busy_qr_cleanup_does_not_block_ack(self):
        ui = self.ui
        ui.qr = 'old'
        ui.path('qr.png').write_bytes(b'old')
        ui.path('cmd').write_text(f'{ui.token}\t1\t100\tpage\thome\t')
        with patch.object(game_ui.api, 'status', {'paired': True}), \
             patch.object(game_ui.bridge, 'load_config', return_value=game_ui.bridge.DEFAULT_CONFIG):
            with patch.object(Path, 'unlink', side_effect=PermissionError()):
                ui.poll({}, 100)
            self.assertIn('ack\t1\n', ui.path('tsv').read_text(encoding='utf-8'))
            ui.poll({}, 101)
        self.assertFalse(ui.path('qr.png').exists())
