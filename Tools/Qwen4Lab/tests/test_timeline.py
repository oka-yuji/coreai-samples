import unittest

from timeline import correlate, measure, phases


class TimingTests(unittest.TestCase):
    def test_overlap_is_counted_only_once(self):
        result = measure((3, 22), [(10, 15, 8), (22, 24, 19), (11, 17, 8), (28, 33, 20)])
        self.assertEqual(result['active'], 14)
        self.assertEqual(result['overlap'], 7)
        self.assertEqual(result['hostEncode'], 19)
        self.assertEqual(result['afterEncode'], 11)
        self.assertEqual(result['gpuAfterEncode'], 7)
        self.assertEqual(result['gapUntilNextSubmission'], 2)
        self.assertEqual(result['gapAfterSubmission'], 7)

    def test_missing_coverage_is_not_zero_time(self):
        self.assertIsNone(measure((0, 7), []))
        for values in [[], [None], [measure((0, 9), [(5, 6, 2)])]]:
            with self.assertRaises(ValueError):
                phases(values, [('steady', 2)])
        with self.assertRaises(ValueError):
            measure((0, 10), [(2, 6, 3)])

    def test_command_link_and_missing_completion(self):
        host = [{'start': '1', 'duration': '12', 'event-type': 'Encode MPSGraph'}]
        submission = {'start': '3', 'duration': '2', 'num-encoders': '1', 'cmdbuffer-id': 'a'}
        gpu = {'start': '9', 'duration': '5', 'cmdbuffer-id': 'a'}
        rows, outside = correlate(host, [submission], [gpu])
        self.assertEqual(outside, 0)
        self.assertEqual(rows[0]['gpuAfterEncode'], 1)
        self.assertEqual(correlate(host, [submission], [])[0], [None])
        with self.assertRaises(ValueError):
            correlate(host, [submission, submission], [gpu])
        with self.assertRaises(ValueError):
            correlate(host, [], [gpu])

    def test_real_phase_boundaries_ignore_unrelated_commands(self):
        hosts = [{'start': str(n), 'duration': '20', 'event-type': 'Encode MPSGraph'} for n in [10, 30]]
        gpu = []
        submissions = []
        for i, at in enumerate([1, 10, 30, 31, 50]):
            submissions.append({'start': str(at - 1), 'duration': '1', 'num-encoders': '1', 'cmdbuffer-id': str(i)})
            gpu.append({'start': str(at + 1), 'duration': '3', 'cmdbuffer-id': str(i)})
        rows, excluded = correlate(hosts, submissions, gpu)
        self.assertEqual(excluded, 2)
        stats = phases(rows, [('prompt', 1), ('transition', 2)])
        self.assertEqual(stats['prompt']['medianNS']['active'], 3)
        self.assertEqual(stats['transition']['medianNS']['active'], 4)
        self.assertEqual(stats['transition']['medianByOrdinalNS'], [3, 3])
        with self.assertRaises(ValueError):
            correlate(hosts + hosts[:1], submissions, gpu)

    def test_process_reference_filters_other_clients(self):
        import io
        from timeline import read
        data = b"""<data><schema><mnemonic>process</mnemonic><mnemonic>start</mnemonic></schema>
        <row><process id="1" fmt="other"/><start-time id="2">10</start-time></row>
        <row><process id="3" fmt="lab"/><start-time ref="2"/></row>
        <row><process ref="3"/><start-time>12</start-time></row></data>"""
        actual = list(read(io.BytesIO(data), 'lab'))
        self.assertEqual([r['start'] for r in actual], ['10', '12'])

    def test_incompatible_prompt_shapes_are_not_aligned(self):
        rows = [measure((0, 7), [(2, 6, 1)]), measure((10, 16), [(12, 14, 10), (15, 20, 12)])]
        with self.assertRaisesRegex(ValueError, 'uniform interval count'):
            phases(rows, [('prompt', 1), ('prompt', 2)])
        self.assertEqual(len(phases(rows, [('prompt', 1), ('steady', 2)])), 2)
