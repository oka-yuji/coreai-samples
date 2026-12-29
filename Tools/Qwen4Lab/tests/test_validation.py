import unittest
import numpy as np
from validation import audit, replay, validate


class VerificationTests(unittest.TestCase):
    def test_prefix_including_full_and_partial_rejections(self):
        for draft, accepted, emitted in [([88, 9],0,(4,)), ([4, 9],1,(4, 5)), ([4, 5],2,(4, 5, 6))]:
            original = [1, 2]
            def step(checkpoint, token):
                checkpoint.append(token)
                return token+1
            window = validate(original, 3, draft, step, list.copy, lambda: False)
            self.assertEqual((window.accepted, window.emitted), (accepted, emitted))
            self.assertEqual(window.state, [1, 2, 3, 4, 5][:3+accepted])
            self.assertEqual(original, [1, 2])
            self.assertEqual(step(window.state, emitted[-1]), emitted[-1]+1)

    def test_interrupted_after_mutation(self):
        state = [1]
        def step(current, token):
            current.append(token)
            return 3
        signals = iter([False, True])
        with self.assertRaises(InterruptedError):
            validate(state, 2, [3], step, list.copy, lambda: next(signals))
        self.assertEqual(state, [1])
        self.assertEqual(validate(state, 2, [4], step, list.copy, lambda: False).emitted, (3,))

    def test_stop_never_feeds_next_step(self):
        w = validate([], 1, [248044, 2], lambda c, t: 248044, list.copy, lambda: False)
        self.assertEqual(w.emitted, (248044,))
        self.assertEqual(replay([1, 2, 3, 248046], [[2, 3], [3], [8]])['accepted'], 2)

    def test_equal_argmax_does_not_certify_state(self):
        serial = np.zeros((2,248320), dtype='<f2')
        batch = serial.copy()
        batch[-1, 0] = 1
        result = audit(batch, serial, dict(conv=True, gdn=False, ple=True), batch[0], serial[0])
        self.assertEqual(result, dict(changedIDs=0, firstMismatch=1, sameState=False, sameNext=True))

    def test_exhaustive_device_window_accounting(self):
        from validation import window_report
        lines = []
        for size in (2, 3):
            for offset in range(14-size):
                for name, count in [('matched', size-1), ('forced', size-2), ('interrupt', 0), ('mtp', 0)]:
                    used = count+1 if name != 'interrupt' else 0
                    lines.append(f'{name} {offset} {size} {count} {used} 2 3 1')
        result = window_report(lines)
        self.assertEqual(result['forced-3']['accepted'], 11)
        self.assertEqual(result['mtp-2']['medianMS'], dict(check=2, replay=3, snapshot=1))
        for bad in (lines[:-1], lines + lines[:1], ['matched 0 2 0 1 2 3 1']+lines[1:]):
            with self.assertRaises(ValueError):
                window_report(bad)

        with self.assertRaisesRegex(ValueError, 'kind=matched offset=0 width=2 accepted=0 consumed=1'):
            window_report(['matched 0 2 0 1 2 3 1']+lines[1:])
