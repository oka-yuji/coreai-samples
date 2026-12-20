import unittest

from idle import schedule


class IdleTests(unittest.TestCase):
    def setUp(self):
        self.rows = []
        for i, mode in enumerate(['split', 'main', 'main', 'split']):
            gaps = [0, 1000, 1500, 2000, 3000, 5000, 6500]
            for gap in gaps if i < 2 else gaps[::-1]:
                self.rows.append(f'{i} {gap} {mode} {gap + .5} {100 + i}')

    def test_actual_gap_and_elapsed_are_separate(self):
        trials = list(schedule(self.rows))
        self.assertEqual(len(trials), 28)
        self.assertEqual(trials[6], ((0, 6500, 'split'), 6500.5, 100))
        self.assertEqual(trials[14], ((2, 6500, 'main'), 6500.5, 102))
        self.assertEqual(trials[-1], ((3, 0, 'split'), .5, 103))

    def test_reject_invalid_or_incomplete_run(self):
        for bad in [[], ['0 1000 split 990 1'], ['0 1000 split 1000 nan'],
                    ['0 1000 main 1000 1'], ['0 0 split 0 1']]:
            with self.assertRaises(ValueError):
                list(schedule(self.rows[:1] + bad + self.rows[2:]))

    def test_failed_measurement_keeps_progress(self):
        import io
        import subprocess
        from pathlib import Path
        from unittest.mock import patch
        from idle import run

        class Keep(io.StringIO):
            def close(self):
                self.flush()

        log = Keep()

        def fail(command, **options):
            self.assertEqual(command[-2:], ['decode', '--idle'])
            self.assertEqual(options['env']['QWEN4_RESIDENCY'], '1')
            self.assertNotIn('stderr', options)
            print(self.rows[0], file=options['stdout'])
            raise subprocess.CalledProcessError(1, command)

        with patch.object(Path, 'open', return_value=log) as opened, patch('subprocess.run', fail):
            with self.assertRaises(subprocess.CalledProcessError):
                run('probe', 'graph', 'rows', 'fixture', 'result')
            opened.assert_called_once_with('x')
            self.assertEqual(log.getvalue(), self.rows[0] + '\n')
