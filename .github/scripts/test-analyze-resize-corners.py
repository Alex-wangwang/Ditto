"""Executable positive/negative, native-free fixtures for the corner auditor."""
import copy
import gzip
import importlib.util
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
SCRIPT = Path(__file__).with_name('analyze-resize-corners.py')
SPEC = importlib.util.spec_from_file_location('resize_corner_auditor', SCRIPT)
AUDIT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(AUDIT)


def write_json(path, value):
    path.write_text(json.dumps(value), encoding='utf-8')


def fixture(folder, *, slow=False, hit=11, radius=24, inject=None, race=False):
    """Synthesize exact schema-2 lossless inputs, never call native leaves."""
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    direction = {10: 'left', 11: 'right', 12: 'top', 15: 'bottom'}[hit]
    name = 'corner-' + ('slow' if slow else 'fast') + '-fixture-' + direction + '-24'
    initial = (120, 120, 184, 184)
    dx, dy = {10: (-1, 0), 11: (1, 0), 12: (0, -1), 15: (0, 1)}[hit]
    capture = [112, 112, 192, 192]
    capture[{10: 0, 11: 2, 12: 1, 15: 3}[hit]] += 96 * (dx if dx else dy)
    capture = tuple(capture)
    width, height = capture[2] - capture[0], capture[3] - capture[1]
    stride = (width * 3 + 3) & ~3
    base = bytes((208, 160, 96)) * width + bytes(stride - width * 3)
    background = base * height
    layout = dict(bounds=AUDIT.as_rect(capture), width=width, height=height, stride=stride, format=AUDIT.FORMAT)
    refs = {}
    for phase in ('pre', 'post'):
        file = name + '.' + phase + '.bgr'
        (folder / file).write_bytes(background)
        refs[phase] = dict(layout, file=file, sha256=AUDIT.sha(background), targetHidden=True)
    begin, delay, cycles, every = 10, 100 if slow else 12, 6 if slow else 24, 1 if slow else 4
    steps, holds = [], []
    elapsed = begin
    origin = dict(X=initial[0] if dx < 0 else initial[2] - 1 if dx else 152,
                  Y=initial[1] if dy < 0 else initial[3] - 1 if dy else 152)

    def bounds_at(offset):
        value = list(initial)
        value[{10: 0, 11: 2, 12: 1, 15: 3}[hit]] += offset * (dx if dx else dy)
        return tuple(value)

    for index in range(cycles * 8):
        cycle, pos = index // 8 + 1, index % 8 + 1
        offset = 24 * (pos if pos <= 4 else 8 - pos)
        elapsed += delay
        point = dict(X=origin['X'] + dx * offset, Y=origin['Y'] + dy * offset)
        bounds = bounds_at(offset)
        steps.append(dict(Cycle=cycle, Step=index + 1, RequestedX=point['X'], RequestedY=point['Y'], ActualX=point['X'], ActualY=point['Y'],
                          LeftButtonDown=True, ElapsedMs=elapsed, WindowWidth=bounds[2] - bounds[0], WindowHeight=bounds[3] - bounds[1]))
        if pos == 4 and cycle % every == 0:
            holds.append(dict(Cycle=cycle, Step=index + 1, Offset=96, StartMs=elapsed, EndMs=elapsed + 120,
                              Requested=point, StartCursor=point, EndCursor=point, StartBounds=AUDIT.as_rect(bounds), EndBounds=AUDIT.as_rect(bounds),
                              LeftButtonDownStart=True, LeftButtonDownEnd=True))
            elapsed += 120
    end = elapsed

    def current_bounds(stamp):
        prior = [step for step in steps if step['ElapsedMs'] <= stamp]
        if not prior:
            return initial
        step = prior[-1]
        return bounds_at(abs(step['RequestedX'] - origin['X']) + abs(step['RequestedY'] - origin['Y']))

    def metadata(index, stamp, bounds, phase):
        return dict(index=index, startMs=stamp, endMs=stamp + 1, sizeBefore=index + 100, sizeAfter=index + 100,
                    before=AUDIT.as_rect(bounds), after=AUDIT.as_rect(bounds), geometryRace=False, motionPhase=phase,
                    geometryBeforeMs=stamp, blitEndMs=stamp + 1, flushEndMs=stamp + 1, copyEndMs=stamp + 1)

    baseline = metadata(-1, 0, initial, 'baseline')
    frames = []
    for index, stamp in enumerate(range(begin, end + 241, 32)):
        phase = 'postRelease' if stamp >= end else 'hold' if any(hold['StartMs'] <= stamp and stamp + 1 <= hold['EndMs'] for hold in holds) else 'moving'
        frames.append(metadata(index, stamp, current_bounds(stamp), phase))
    if race:
        frames[4]['sizeAfter'] += 1
        frames[4]['geometryRace'] = True
    natives = []
    injected = False
    history = [0] * height
    for frame in [baseline, *frames]:
        bounds = AUDIT.rect(frame['after'], 'test.after')
        data = bytearray(background)
        # Draw a mathematically rounded white window, with one legitimate
        # black foreground pixel. It must be counted without becoming a corner.
        for sy in range(bounds[1], bounds[3]):
            for sx in range(bounds[0], bounds[2]):
                cx = bounds[0] + radius if sx < bounds[0] + radius else bounds[2] - radius - 1 if sx >= bounds[2] - radius else sx
                cy = bounds[1] + radius if sy < bounds[1] + radius else bounds[3] - radius - 1 if sy >= bounds[3] - radius else sy
                if (sx - cx) ** 2 + (sy - cy) ** 2 <= radius ** 2:
                    at = (sy - capture[1]) * stride + (sx - capture[0]) * 3
                    data[at:at + 3] = bytes((240, 240, 240))
        at = (152 - capture[1]) * stride + (152 - capture[0]) * 3
        data[at:at + 3] = bytes(3)
        if inject == 'corner' and not injected and frame['index'] == 4:
            rows = AUDIT.rounded_exterior(bounds, capture, radius)
            y = next(index for index, bits in enumerate(rows) if bits)
            x = next(AUDIT.set_positions(rows[y]))
            at = y * stride + x * 3
            data[at:at + 3] = bytes(3)
            injected = True
        if inject == 'released' and not injected:
            expanded = (bounds[0] - 1, bounds[1] - 1, bounds[2] + 1, bounds[3] + 1)
            released = AUDIT.subtract(history, AUDIT.rectangle_rows(expanded, capture))
            if any(released):
                y = next(index for index, bits in enumerate(released) if bits)
                x = next(AUDIT.set_positions(released[y]))
                at = y * stride + x * 3
                data[at:at + 3] = bytes(3)
                injected = True
        natives.append(bytes(data))
        history = AUDIT.union(history, AUDIT.rectangle_rows(bounds, capture))
    if inject:
        assert injected
    archive = gzip.compress(b'DQPFAST1' + struct.pack('<4i', width, height, stride, len(natives)) + b''.join(natives), mtime=0)
    archive_name = name + '.frames.bgr.gz'
    (folder / archive_name).write_bytes(archive)
    case = dict(schemaVersion=2, name=name, profile=dict(stepPixels=24, stepDelayMs=delay, amplitude=96, cycles=cycles, totalSteps=cycles * 8,
                minimumAverageSpeed=100 if slow else 600, holdEveryCycles=every, holdDurationMs=120, expectedPeakHolds=6),
                hitTest=hit, capture=dict(layout, masked=False, method='BitBlt', guard=8),
                input=dict(fullWindowDragging=True, enteredBeforeMovement=True, inputError=None, startCursor=origin, workArea=AUDIT.as_rect((0, 0, 1024, 768)),
                           before=AUDIT.as_rect(initial), after=AUDIT.as_rect(initial), motionStartMs=begin, motionEndMs=end, buttonUpMs=end,
                           motionPixels=len(steps) * 24, averageSpeedPxPerSecond=len(steps) * 24000.0 / (end - begin),
                           maxWidthChange=96 if dx else 0, maxHeightChange=96 if dy else 0, steps=steps, peakHolds=holds),
                sampling=dict(bufferExhausted=False, captureError=None, frameCount=len(frames)),
                pixels=dict(nearBlackMaxChannel=8, solidSquare=8, thinWidth=2, longSide=24, radiusPixels=radius, baseline=baseline),
                frames=frames, files=dict(archive=archive_name, archiveSha256=AUDIT.sha(archive)),
                messages=dict(WM_ENTERSIZEMOVE=1, WM_EXITSIZEMOVE=1, WM_SIZE=50), liveResizePaint=50, passed=True, errors=[])
    path = folder / (name + '.json')
    write_json(path, case)
    backdrop = dict(schemaVersion=1, expectedRgb=[96, 160, 208], channelTolerance=0, cases=[dict(case=path.name, **refs)])
    write_json(folder / 'backdrop.json', backdrop)
    return path, case, backdrop


class CornerAuditTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='ditto-corner-fixture-')
        self.folder = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def audit(self):
        return AUDIT.analyze(self.folder, self.folder / 'backdrop.json')

    def test_fast_and_slow_all_edges_positive(self):
        for slow in (False, True):
            for hit in (10, 11, 12, 15):
                with self.subTest(slow=slow, hit=hit):
                    folder = self.folder / (str(slow) + '-' + str(hit))
                    fixture(folder, slow=slow, hit=hit, radius=12 if slow else 24)
                    result = AUDIT.analyze(folder, folder / 'backdrop.json')
                    self.assertEqual(result['status'], 'pass', result['errors'])
                    self.assertTrue(result['passed'])
                    self.assertEqual(result['cases'][0]['motion']['trajectorySteps'], 48 if slow else 192)
                    self.assertGreater(result['cases'][0]['totals']['fullCapture.nearBlackPixels'], 0)
                    self.assertEqual(result['cases'][0]['candidates'], [])
                    self.assertEqual(result['inputHashesBefore'], result['inputHashesAfter'])

    def test_one_pixel_corner_is_candidate_without_old_shape(self):
        fixture(self.folder, inject='corner')
        result = self.audit()
        self.assertEqual(result['status'], 'candidate', result['errors'])
        candidate = result['cases'][0]['candidates'][0]
        self.assertEqual(candidate['domain'], 'currentModeledCutCorners')
        self.assertEqual(candidate['nearBlackPixels'], 1)
        self.assertIsNone(candidate['firstOriginalThresholdShape'])
        self.assertEqual(candidate['components']['largestPixels'], 1)

    def test_old_released_area_is_candidate(self):
        fixture(self.folder, slow=True, hit=10, inject='released')
        result = self.audit()
        self.assertEqual(result['status'], 'candidate', result['errors'])
        self.assertIn('historicalRectReleasedBeyondOnePixelBoundary', {item['domain'] for item in result['cases'][0]['candidates']})

    def test_race_is_retained_with_candidate(self):
        fixture(self.folder, inject='corner', race=True)
        result = self.audit()
        self.assertEqual(result['status'], 'candidate', result['errors'])
        self.assertTrue(result['cases'][0]['candidates'][0]['geometryRace'])
        self.assertTrue(result['cases'][0]['frames'][5]['sourceFrame']['geometryRace'])

    def test_dark_reference_is_inconclusive(self):
        _, _, metadata = fixture(self.folder)
        entry = metadata['cases'][0]['post']
        path = self.folder / entry['file']
        value = bytearray(path.read_bytes())
        value[0:3] = bytes(3)
        path.write_bytes(value)
        entry['sha256'] = AUDIT.sha(value)
        write_json(self.folder / 'backdrop.json', metadata)
        result = self.audit()
        self.assertEqual(result['status'], 'inconclusive')
        self.assertFalse(result['cases'][0]['background']['verified'])

    def test_short_trajectory_is_not_pass(self):
        path, case, _ = fixture(self.folder, slow=True)
        case['input']['steps'].pop()
        write_json(path, case)
        result = self.audit()
        self.assertEqual(result['status'], 'inconclusive')
        self.assertTrue(any('trajectory' in item for item in result['errors']))

    def test_clamped_cursor_is_not_pass(self):
        path, case, _ = fixture(self.folder)
        case['input']['steps'][0]['ActualX'] -= 1
        write_json(path, case)
        result = self.audit()
        self.assertEqual(result['status'], 'inconclusive')
        self.assertTrue(any('cursor' in item for item in result['errors']))

    def test_raw_trailing_member_rejected(self):
        path, case, _ = fixture(self.folder)
        raw = self.folder / case['files']['archive']
        content = raw.read_bytes() + gzip.compress(b'unexpected', mtime=0)
        raw.write_bytes(content)
        case['files']['archiveSha256'] = AUDIT.sha(content)
        write_json(path, case)
        self.assertEqual(self.audit()['status'], 'invalid')

    def test_hash_mismatch_rejected(self):
        path, case, _ = fixture(self.folder)
        case['files']['archiveSha256'] = '0' * 64
        write_json(path, case)
        self.assertEqual(self.audit()['status'], 'invalid')

    def test_case_set_mismatch_rejected(self):
        fixture(self.folder)
        metadata = json.loads((self.folder / 'backdrop.json').read_text())
        metadata['cases'][0]['case'] = 'missing.json'
        write_json(self.folder / 'backdrop.json', metadata)
        with self.assertRaises(AUDIT.EvidenceError):
            self.audit()

    def test_raw_decoder_rejects_truncation(self):
        fixture(self.folder)
        content = gzip.compress(b'DQPFAST1' + struct.pack('<4i', 1, 1, 4, 2) + bytes(7), mtime=0)
        with self.assertRaises(AUDIT.EvidenceError):
            list(AUDIT.read_frames(content, 1, 1, 4, 2))

    def test_shape_and_components_exact(self):
        capture = (100, 200, 132, 232)
        for width, height in AUDIT.SHAPES:
            rows = [AUDIT.row_bits(3, 3 + width, 32) if 4 <= y < 4 + height else 0 for y in range(32)]
            shape = AUDIT.first_shape(rows, capture)
            self.assertEqual((shape['width'], shape['height']), (width, height))
            component = AUDIT.components(rows, capture)
            self.assertEqual(component['count'], 1)
            self.assertEqual(component['largestPixels'], width * height)
        rows = [1, 1 << 8, 1 << 16]
        self.assertEqual(AUDIT.components(rows, capture)['largestPixels'], 3)

    def test_component_geometry_against_independent_flood_fill(self):
        import random
        generator = random.Random(73)
        for _ in range(100):
            points = {(x, y) for y in range(12) for x in range(13) if generator.randrange(5) == 0}
            rows = [sum(1 << (x * 8) for x, py in points if py == y) for y in range(12)]
            remaining = set(points)
            expected = []
            while remaining:
                pending = [remaining.pop()]
                size = 0
                while pending:
                    x, y = pending.pop()
                    size += 1
                    for dx in (-1, 0, 1):
                        for dy in (-1, 0, 1):
                            point = (x + dx, y + dy)
                            if point in remaining:
                                remaining.remove(point)
                                pending.append(point)
                expected.append(size)
            actual = AUDIT.components(rows, (0, 0, 13, 12))
            self.assertEqual(actual['count'], len(expected))
            self.assertEqual(actual['largestPixels'], max(expected, default=0))

    def test_backdrop_visibility_contract_rejected(self):
        _, _, metadata = fixture(self.folder)
        metadata['cases'][0]['pre']['targetHidden'] = False
        write_json(self.folder / 'backdrop.json', metadata)
        result = self.audit()
        self.assertEqual(result['status'], 'invalid')

    def test_partial_corner_coverage_is_inconclusive(self):
        path, case, _ = fixture(self.folder)
        # A larger declared guard asks for unavailable full-corner pixels.
        case['capture']['guard'] = 9
        write_json(path, case)
        result = self.audit()
        self.assertEqual(result['status'], 'inconclusive')
        self.assertTrue(any('clipped' in item for item in result['errors']))

    def test_cli_json_and_exit_codes(self):
        path, case, metadata = fixture(self.folder)
        output = self.folder / 'corner-analysis.json'
        command = [sys.executable, '-B', str(SCRIPT), '--input', str(self.folder), '--backdrop', str(self.folder / 'backdrop.json'), '--output', str(output)]
        result = subprocess.run(command, capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(json.loads(output.read_text())['status'], 'pass')
        # Existing report is ignored as a case and can be replaced safely.
        case['files']['archiveSha256'] = 'f' * 64
        write_json(path, case)
        result = subprocess.run(command, capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertEqual(json.loads(output.read_text())['status'], 'invalid')


if __name__ == '__main__':
    unittest.main(verbosity=2)
