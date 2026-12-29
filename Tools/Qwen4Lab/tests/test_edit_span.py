import unittest
import numpy as np
from edit_span import edit, train


class SpanTests(unittest.TestCase):
    policy = dict(fillers=['um,'], risk=['no', 'only', 'instead', 'allow', 'cancel'], ambiguous=['maybe'],
                  alphabet='[a-z]+', endings=['check'], grammar='[a-z]+check', period='.', particle='x')

    def test_guards_win_over_a_confident_prediction(self):
        w = np.zeros((11,4))
        w[0, 1] = 50
        self.assertEqual(edit('um,logcheck', self.policy, w), 'logcheck')
        for text in ['um,nocheck', 'um,onlycheck', 'um,insteadcheck', 'um,allowcheck',
                     'um,cancelcheck', 'um,"x"check', 'um,`x`check', 'um,1check', 'um,um,xcheck']:
            self.assertIsNone(edit(text, self.policy, w))

    def test_evaluation_data_is_excluded(self):
        rows = [('logcheck', 0), ('um,logcheck', 1), ('logxum,check', 2), ('nocheck', 3)]
        with self.assertRaisesRegex(ValueError, 'Evaluation overlap'):
            train(rows, self.policy, {'um,logcheck'})

    def test_internal_deletion_is_exact_and_ambiguous_spans_defer(self):
        w = np.zeros((11, 4))
        w[0, 2] = 40
        self.assertEqual(edit('logxum,check', self.policy, w), 'logxcheck')
        for text in ('logum,check', 'logxum,um,check', 'logxum,onlycheck', 'logxum,check!'):
            self.assertIsNone(edit(text, self.policy, w))
        w.fill(0)
        self.assertIsNone(edit('logxum,check', self.policy, w))
        w[0, 1] = np.nan
        self.assertIsNone(edit('logxum,check', self.policy, w))

    def test_model_cannot_authorize_numeric_or_punctuated_inputs(self):
        w = np.zeros((11, 4))
        w[0, 1] = 30
        broad = dict(self.policy, grammar='.*', alphabet='.*')
        for text in ('um,12check', 'um,\u4e09check', 'um,"yes"check', 'um,x\u200bycheck'):
            self.assertIsNone(edit(text, broad, w))
        self.assertIsNone(edit('um,safecheck', self.policy, np.ones((11, 1))))

    def test_training_exercises_all_routes(self):
        rows = [('logcheck', 0), ('um,logcheck', 1), ('logxum,check', 2), ('nocheck', 3)]
        model = train(rows, self.policy, set())
        self.assertEqual(model.shape, (11, 4))
        self.assertTrue(np.isfinite(model).all())
        with self.assertRaises(ValueError):
            train(rows[:-1], self.policy, set())

    def test_route_checks_run_before_labels_and_count_fallback(self):
        from evaluate_edits import assess, parse_examples
        cases = [dict(text='um,logcheck', expected='logcheck'), dict(text='cancelcheck', expected=None)]
        with self.assertRaises(ValueError):
            parse_examples(cases+cases)
        events = []
        def normal(text):
            events.append('normal')
            return dict(version=1, status='ok', value=text.removeprefix('um,'))
        def route(text):
            events.append('route')
            return 'logcheck' if text.startswith('um,') else None
        result = assess(cases, route, normal)
        self.assertEqual((result['edited'], result['deferred'], result['differing'], result['incorrect']), (1,1,0,0))
        self.assertEqual(events, ['normal','route','route','normal','route','normal','normal','normal','route','normal'])
        bad = assess(cases, lambda t: 'logcheck', normal)
        self.assertEqual((bad['incorrect'],bad['differing']), (1,1))

    def test_group_survivor_after_launcher_exit(self):
        from unittest.mock import Mock, patch, call
        import signal
        from evaluate_edits import shutdown, require_exit
        child = Mock(pid=3097)
        child.poll.return_value = 0
        child.wait.return_value = 0
        child.stdout.read.return_value = None
        with self.assertRaisesRegex(ValueError, 'Unclean'):
            require_exit(child)
        def signal_group(pid, action):
            if action == signal.SIGKILL:
                child.stopped = True
            if action == 0 and child.stopped:
                raise ProcessLookupError
        child.stopped = False
        with patch('os.killpg', side_effect=signal_group) as stop:
            shutdown(child, grace=0)
            signals = [item for item in stop.call_args_list if item.args[1] != 0]
            self.assertEqual(signals, [call(3097, signal.SIGTERM), call(3097, signal.SIGKILL)])
            child.stdout.read.return_value = b''
            require_exit(child)
            shutdown(child, grace=0)
            self.assertEqual(len([item for item in stop.call_args_list if item.args[1]]), 2)

    def test_partial_writes_and_reads_on_success(self):
        from evaluate_edits import exchange
        from unittest.mock import Mock, patch
        child = Mock()
        readiness = [([], [child.stdin], [])]*2 + [([child.stdout], [], [])]*2
        with patch('select.select', side_effect=readiness), patch('os.write', side_effect=[1,2]), \
                patch('os.read', side_effect=[b'{"status":', b'"ok"}\n']):
            self.assertEqual(exchange(child, b'{}\n'), {'status': 'ok'})

    def test_partial_reply_is_bounded(self):
        from evaluate_edits import exchange
        from unittest.mock import Mock, patch
        child = Mock()
        readiness = [([], [child.stdin], []), ([child.stdout], [], []), ([], [], [])]
        with patch('select.select', side_effect=readiness), patch('os.write', return_value=2),                 patch('os.read', return_value=b'{'):
            with self.assertRaises(TimeoutError):
                exchange(child, b'{}')

    def test_zombie_only_group_must_be_observed_before_ignoring_eperm(self):
        import errno
        from unittest.mock import Mock, patch
        from evaluate_edits import require_exit, shutdown
        proc = Mock(pid=3097)
        proc.wait.return_value = 0
        proc.stdout.read.return_value = b''
        denied = PermissionError(errno.EPERM, 'Permission denied')
        with patch('os.killpg', side_effect=denied) as signal, patch('subprocess.run') as inspect:
            inspect.return_value.stdout = '3097 Z+\n3098 S\n'
            require_exit(proc)
            signal.side_effect = [None, denied, denied]
            shutdown(proc, grace=0)
            signal.side_effect = denied
            inspect.return_value.stdout = '3097 Z\n3097 S\n'
            with self.assertRaises(PermissionError):
                require_exit(proc)
            for output in ('', '3097', '3097 invalid', 'missing Z'):
                inspect.return_value.stdout = output
                with self.assertRaisesRegex(RuntimeError, 'verify service group'):
                    require_exit(proc)
            inspect.reset_mock()
            signal.side_effect = PermissionError(errno.EACCES, 'Denied')
            with self.assertRaises(PermissionError):
                require_exit(proc)
            inspect.assert_not_called()
