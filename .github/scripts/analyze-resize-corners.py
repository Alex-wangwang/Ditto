"""Audit unmasked resize evidence against two measured, clean backdrop frames.

Only the Python standard library is used. No windows, processes, input, or
clipboard are accessed. This supplements the existing interior pixel gate;
its near-black threshold and three solid-shape measurements are unchanged.
An exterior near-black pixel is a presentation candidate, not a root cause.

CLI: --input FOLDER --backdrop FOLDER/backdrop.json --output REPORT.json
Exit codes: 0 pass, 1 candidate/inconclusive, 2 invalid evidence or arguments.

Backdrop schema 1 has expectedRgb [96,160,208], channelTolerance 0 and cases.
Each case has a relative case JSON path, and pre/post objects containing file,
sha256, bounds (Left/Top/Right/Bottom), width, height, stride, format
"BGR24 top-down padded rows", and targetHidden true. All paths are relative
to --input. References are naked, complete BGR frames, without a header.
"""
from __future__ import annotations

import argparse
from collections import Counter
from functools import reduce
import hashlib
import json
import math
import operator
from pathlib import Path
from statistics import median
import struct
import sys
import zlib

FORMAT = 'BGR24 top-down padded rows'
COORDS = ('Left', 'Top', 'Right', 'Bottom')
NEAR_BLACK = bytes([1] * 9 + [0] * 247)
RGB = [96, 160, 208]
SHAPES = ((8, 8), (2, 24), (24, 2))
MAX_FILE_BYTES = 64 * 1024 * 1024


class EvidenceError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise EvidenceError(message)


def integer(value, label, low=None, high=None):
    require(type(value) is int, label + ' must be an integer')
    require(low is None or value >= low, label + ' is too small')
    require(high is None or value <= high, label + ' is too large')
    return value


def rect(value, label):
    require(isinstance(value, dict) and set(value) == set(COORDS), label + ' must have exactly LTRB coordinates')
    result = tuple(integer(value[key], label + '.' + key) for key in COORDS)
    require(result[0] < result[2] and result[1] < result[3], label + ' is empty/inverted')
    return result


def as_rect(value):
    return dict(zip(COORDS, value))


def sha(data):
    return hashlib.sha256(data).hexdigest()


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, 'duplicate JSON key: ' + key)
        result[key] = value
    return result


def json_bytes(data, label):
    try:
        result = json.loads(data.decode('utf-8-sig'), object_pairs_hook=unique_object)
    except (UnicodeError, json.JSONDecodeError) as exc:
        raise EvidenceError('invalid JSON: ' + label) from exc
    require(isinstance(result, dict), label + ' must be an object')
    return result


class Inputs:
    def __init__(self, root):
        self.root = Path(root).resolve()
        self.hashes = {}

    def path(self, relative):
        require(isinstance(relative, str) and relative and not Path(relative).is_absolute(), 'input path must be relative')
        path = (self.root / relative).resolve()
        require(path.is_relative_to(self.root), 'input path escapes input folder')
        return path

    def read(self, path, expected=None):
        path = Path(path).resolve()
        require(path.is_relative_to(self.root), 'input file escapes input folder')
        require(path.is_file() and 0 < path.stat().st_size <= MAX_FILE_BYTES, 'missing/oversize input: ' + str(path))
        data = path.read_bytes()
        digest = sha(data)
        relative = path.relative_to(self.root).as_posix()
        require(relative not in self.hashes or self.hashes[relative] == digest, 'input changed during analysis: ' + relative)
        if expected is not None:
            require(isinstance(expected, str) and len(expected) == 64 and digest == expected.lower(), 'SHA256 differs: ' + relative)
        self.hashes[relative] = digest
        return data

    def verify_unchanged(self):
        after = {}
        for relative, digest in self.hashes.items():
            after[relative] = sha(self.path(relative).read_bytes())
            require(after[relative] == digest, 'input changed after analysis: ' + relative)
        return after


def row_bits(left, right, width):
    left, right = max(0, left), min(width, right)
    return (((1 << (8 * (right - left))) - 1) // 255) << (8 * left) if left < right else 0


def rectangle_rows(bounds, capture):
    left, top, right, bottom = bounds
    cl, ct, cr, cb = capture
    bits = row_bits(left - cl, right - cl, cr - cl)
    return [bits if top <= y < bottom else 0 for y in range(ct, cb)]


def union(*masks):
    return [reduce(operator.or_, items) for items in zip(*masks)]


def intersect(first, second):
    return [a & b for a, b in zip(first, second)]


def subtract(first, second):
    return [a & ~b for a, b in zip(first, second)]


def count(rows):
    return sum(row.bit_count() for row in rows)


def rounded_exterior(bounds, capture, radius, margin=1):
    """Inside the outer rect, definitely outside an ideal r arc plus 1px.

    This integer-circle model is explicitly not a recovered Windows HRGN.
    No interior intersection or original inset mask is used.
    """
    left, top, right, bottom = bounds
    cl, ct, cr, cb = capture
    width = cr - cl
    result = [0] * (cb - ct)
    if not radius:
        return result
    require(right - left >= radius * 2 and bottom - top >= radius * 2, 'radius exceeds half window size')
    squared = (radius + margin) ** 2
    for y in range(max(top, ct), min(bottom, cb)):
        if y < top + radius:
            dy = top + radius - y
        elif y >= bottom - radius:
            dy = y - (bottom - radius - 1)
        else:
            continue
        dx = math.isqrt(max(0, squared - dy * dy))
        # Strict > expanded circle. The floor/single-pixel endpoints below
        # retain the complete boundary band as unknown rather than rounding in.
        first_right = min(left + radius, left + radius - dx)
        last_left = max(right - radius, right - radius - 1 + dx + 1)
        result[y - ct] = (row_bits(left - cl, first_right - cl, width) |
                          row_bits(last_left - cl, right - cl, width))
    return result


def black_rows(pixels, width, height, stride):
    result = []
    for y in range(height):
        row = pixels[y * stride:y * stride + width * 3]
        result.append(int.from_bytes(row[0::3].translate(NEAR_BLACK), 'little') &
                      int.from_bytes(row[1::3].translate(NEAR_BLACK), 'little') &
                      int.from_bytes(row[2::3].translate(NEAR_BLACK), 'little'))
    return result


def run_ends(bits, length):
    result = bits
    # Only 2/8/24 are used; the doubling decomposition avoids per-pixel work.
    span = 1
    while span * 2 <= length:
        result &= result << (span * 8)
        span *= 2
    if span < length:
        result &= result << ((length - span) * 8)
    return result


def first_shape(rows, capture):
    if not any(rows):
        return None
    for y in range(len(rows)):
        for width, height in SHAPES:
            if y + 1 < height:
                continue
            ends = run_ends(reduce(operator.and_, rows[y + 1 - height:y + 1]), width)
            if ends:
                x = ((ends & -ends).bit_length() - 1) // 8
                return dict(width=width, height=height, bounds=as_rect((capture[0] + x + 1 - width,
                            capture[1] + y + 1 - height, capture[0] + x + 1, capture[1] + y + 1)))
    return None


def set_positions(bits):
    while bits:
        bit = bits & -bits
        yield (bit.bit_length() - 1) // 8
        bits ^= bit


def components(rows, capture):
    """Exact eight-connected components, from lossless horizontal runs."""
    parent, areas, boxes = [], [], []

    def find(index):
        while parent[index] != index:
            parent[index] = parent[parent[index]]
            index = parent[index]
        return index

    def merge(first, second):
        first, second = find(first), find(second)
        if first == second:
            return
        if areas[first] < areas[second]:
            first, second = second, first
        parent[second] = first
        areas[first] += areas[second]
        a, b = boxes[first], boxes[second]
        boxes[first] = (min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3]))

    previous = []
    for y, bits in enumerate(rows):
        starts = set_positions(bits & ~(bits << 8))
        ends = set_positions(bits & ~(bits >> 8))
        current = []
        cursor = 0
        for left, right in zip(starts, ends):
            index = len(parent)
            parent.append(index)
            areas.append(right - left + 1)
            boxes.append((left, y, right + 1, y + 1))
            current.append((left, right, index))
            while cursor < len(previous) and previous[cursor][1] < left - 1:
                cursor += 1
            scan = cursor
            while scan < len(previous) and previous[scan][0] <= right + 1:
                merge(index, previous[scan][2])
                scan += 1
        previous = current
    items = []
    for index in range(len(parent)):
        if find(index) == index:
            left, top, right, bottom = boxes[index]
            items.append(dict(pixels=areas[index], bounds=as_rect((capture[0] + left, capture[1] + top,
                              capture[0] + right, capture[1] + bottom))))
    items.sort(key=lambda item: (-item['pixels'], item['bounds']['Top'], item['bounds']['Left']))
    return dict(connectivity=8, count=len(items), largestPixels=items[0]['pixels'] if items else 0,
                largestBounds=items[0]['bounds'] if items else None,
                atLeast64Pixels=sum(item['pixels'] >= 64 for item in items), largest=items[:8])


def domain_stats(black, mask, capture, with_components=True):
    selected = intersect(black, mask)
    near_count = count(selected)
    result = dict(domainPixels=count(mask), nearBlackPixels=near_count,
                  firstOriginalThresholdShape=first_shape(selected, capture) if near_count >= 48 else None)
    if with_components:
        result['components'] = components(selected, capture)
    return result


def corner_squares(bounds, radius, guard):
    left, top, right, bottom = bounds
    extent = radius + 2
    return [('topLeft', (left - guard, top - guard, left + extent, top + extent)),
            ('topRight', (right - extent, top - guard, right + guard, top + extent)),
            ('bottomLeft', (left - guard, bottom - extent, left + extent, bottom + guard)),
            ('bottomRight', (right - extent, bottom - extent, right + guard, bottom + guard))]


def read_frames(data, width, height, stride, frame_count):
    require(2 <= frame_count <= 513, 'raw frame count outside schema 2 capacity')
    inflater = zlib.decompressobj(31)
    pending = data

    def read_exact(length):
        nonlocal pending
        try:
            result = inflater.decompress(pending, length)
        except zlib.error as exc:
            raise EvidenceError('damaged gzip frame stream') from exc
        pending = inflater.unconsumed_tail
        require(len(result) == length, 'truncated gzip frame stream')
        return result

    require(read_exact(24) == b'DQPFAST1' + struct.pack('<4i', width, height, stride, frame_count), 'raw binary header differs')
    for _ in range(frame_count):
        yield read_exact(stride * height)
    try:
        extra = inflater.decompress(pending, 1)
    except zlib.error as exc:
        raise EvidenceError('invalid gzip ending') from exc
    require(not extra and inflater.eof and not inflater.unused_data and not inflater.unconsumed_tail,
            'extra gzip pixels/member/trailer or missing ending')


def layout(value, label):
    require(isinstance(value, dict), label + ' must be an object')
    bounds = rect(value.get('bounds'), label + '.bounds')
    width = integer(value.get('width'), label + '.width', 1, 2048)
    height = integer(value.get('height'), label + '.height', 1, 2048)
    stride = integer(value.get('stride'), label + '.stride', 4)
    require(bounds[2] - bounds[0] == width and bounds[3] - bounds[1] == height, label + ' bounds differ from size')
    require(stride == (width * 3 + 3) & ~3 and value.get('format') == FORMAT, label + ' native format/stride differs')
    return bounds, width, height, stride


def contains(outer, inner):
    return outer[0] <= inner[0] <= inner[2] <= outer[2] and outer[1] <= inner[1] <= inner[3] <= outer[3]


def verify_references(inputs, reference, capture, expected_rgb, tolerance):
    records = []
    cropped = []
    for key in ('pre', 'post'):
        value = reference.get(key)
        bounds, width, height, stride = layout(value, 'backdrop.' + key)
        require(value.get('targetHidden') is True, 'reference did not hide the isolated target: ' + key)
        require(contains(bounds, capture), 'reference does not cover complete capture: ' + key)
        data = inputs.read(inputs.path(value.get('file')), value.get('sha256'))
        require(len(data) == stride * height, 'reference byte length differs: ' + key)
        rows = []
        mismatch = 0
        first = None
        bgr = list(reversed(expected_rgb))
        for sy in range(capture[1], capture[3]):
            at = (sy - bounds[1]) * stride + (capture[0] - bounds[0]) * 3
            row = data[at:at + (capture[2] - capture[0]) * 3]
            rows.append(row)
            for channel in range(3):
                lower, upper = bgr[channel] - tolerance, bgr[channel] + tolerance
                table = bytes(int(lower <= byte <= upper) for byte in range(256))
                valid = row[channel::3].translate(table)
                bad = valid.count(0)
                mismatch += bad
                if bad and first is None:
                    first = dict(X=capture[0] + valid.index(0), Y=sy, channelBgr=channel)
        cropped.append(b''.join(rows))
        records.append(dict(phase=key, file=value['file'], sha256=sha(data), bounds=as_rect(bounds),
                            checkedPixels=(capture[2] - capture[0]) * (capture[3] - capture[1]),
                            mismatchedChannels=mismatch, firstMismatch=first, targetHidden=True))
    difference = sum(a != b for a, b in zip(cropped[0], cropped[1]))
    verified = all(item['mismatchedChannels'] == 0 for item in records) and difference == 0
    return dict(verified=verified, expectedRgb=expected_rgb, channelTolerance=tolerance, references=records,
                prePostDifferentChannels=difference,
                meaning='Every same-screen capture pixel measured clean before and after; no claim about continuous intermediate presentation.')


def validate_motion(case, frames):
    profile, source, sampling = (case.get(key) for key in ('profile', 'input', 'sampling'))
    require(all(isinstance(item, dict) for item in (profile, source, sampling)), 'missing profile/input/sampling')
    slow = profile.get('stepDelayMs') == 100
    expected = dict(stepPixels=24, stepDelayMs=100 if slow else 12, amplitude=96, cycles=6 if slow else 24,
                    totalSteps=48 if slow else 192, minimumAverageSpeed=100 if slow else 600,
                    holdEveryCycles=1 if slow else 4, holdDurationMs=120, expectedPeakHolds=6)
    for key, value in expected.items():
        require(profile.get(key) == value and type(profile.get(key)) is type(value), 'profile differs: ' + key)
    errors = []

    def check(condition, message):
        if not condition:
            errors.append(message)

    check(source.get('fullWindowDragging') is True and source.get('enteredBeforeMovement') is True, 'real full-window modal trajectory not confirmed')
    check(not source.get('inputError') and not sampling.get('captureError'), 'source input/capture error')
    steps, holds = source.get('steps'), source.get('peakHolds')
    require(isinstance(steps, list) and isinstance(holds, list), 'missing real input steps/holds')
    check(len(steps) == expected['totalSteps'], 'incomplete real trajectory length')
    check(len(holds) == 6, 'incomplete held peak intervals')
    hit = integer(case.get('hitTest'), 'hitTest')
    require(hit in (10, 11, 12, 15), 'unsupported resize edge')
    dx, dy = {10: (-1, 0), 11: (1, 0), 12: (0, -1), 15: (0, 1)}[hit]
    start = source.get('startCursor')
    require(isinstance(start, dict), 'missing cursor origin')
    sx, sy = integer(start.get('X'), 'startCursor.X'), integer(start.get('Y'), 'startCursor.Y')
    before = rect(source.get('before'), 'input.before')
    after = rect(source.get('after'), 'input.after')
    work = rect(source.get('workArea'), 'input.workArea')
    previous_time = -1
    max_width = max_height = 0
    for index, step in enumerate(steps):
        require(isinstance(step, dict), 'input step must be an object')
        cycle, pos = index // 8 + 1, index % 8 + 1
        offset = 24 * (pos if pos <= 4 else 8 - pos)
        requested = (sx + dx * offset, sy + dy * offset)
        actual_requested = tuple(integer(step.get(key), 'step.' + key) for key in ('RequestedX', 'RequestedY'))
        actual = tuple(integer(step.get(key), 'step.' + key) for key in ('ActualX', 'ActualY'))
        stamp = integer(step.get('ElapsedMs'), 'step.ElapsedMs', 0)
        check(step.get('Cycle') == cycle and step.get('Step') == index + 1, 'step/cycle numbering differs at ' + str(index + 1))
        check(actual_requested == actual == requested and step.get('LeftButtonDown') is True, 'cursor/button trajectory differs at ' + str(index + 1))
        check(work[0] <= actual[0] < work[2] and work[1] <= actual[1] < work[3], 'cursor outside work area')
        check(stamp >= previous_time, 'input time moved backwards')
        previous_time = stamp
        max_width = max(max_width, abs(integer(step.get('WindowWidth'), 'step.WindowWidth', 1) - (before[2] - before[0])))
        max_height = max(max_height, abs(integer(step.get('WindowHeight'), 'step.WindowHeight', 1) - (before[3] - before[1])))
    begin = integer(source.get('motionStartMs'), 'motionStartMs', 0)
    end = integer(source.get('motionEndMs'), 'motionEndMs', begin + 1)
    button_up = integer(source.get('buttonUpMs'), 'buttonUpMs', end)
    motion_pixels = len(steps) * 24
    speed = motion_pixels * 1000.0 / (end - begin)
    check(source.get('motionPixels') == motion_pixels, 'motion distance differs from actual trajectory')
    declared_speed = source.get('averageSpeedPxPerSecond')
    check(type(declared_speed) in (int, float) and math.isfinite(declared_speed) and abs(declared_speed - speed) <= 1e-7, 'declared average speed differs')
    check(speed >= expected['minimumAverageSpeed'], 'actual average speed below fixed profile minimum')
    check((max_width if dx else max_height) >= 48, 'expected window dimension was not resized')
    check(source.get('maxWidthChange') == max_width and source.get('maxHeightChange') == max_height, 'declared extent differs from actual input records')
    peak = list(before)
    peak[{10: 0, 11: 2, 12: 1, 15: 3}[hit]] += 96 * (dx if dx else dy)
    for index, hold in enumerate(holds):
        require(isinstance(hold, dict), 'peak hold must be an object')
        cycle = (index + 1) * expected['holdEveryCycles']
        check(hold.get('Cycle') == cycle and hold.get('Step') == (cycle - 1) * 8 + 4 and hold.get('Offset') == 96, 'peak cycle/step differs')
        hs, he = integer(hold.get('StartMs'), 'hold.StartMs', 0), integer(hold.get('EndMs'), 'hold.EndMs', 0)
        check(begin <= hs < he <= end and he - hs >= 120, 'peak interval missing held duration')
        point = dict(X=sx + dx * 96, Y=sy + dy * 96)
        check(hold.get('Requested') == point and hold.get('StartCursor') == point and hold.get('EndCursor') == point and
              hold.get('LeftButtonDownStart') is True and hold.get('LeftButtonDownEnd') is True, 'peak cursor/button differs')
        check(rect(hold.get('EndBounds'), 'hold.EndBounds') == tuple(peak), 'peak window size differs')
    check(not sampling.get('bufferExhausted') and len(frames) >= 40, 'too few samples or frame buffer exhausted')
    check(sampling.get('frameCount') == len(frames), 'declared frame count differs')
    gaps = [b['startMs'] - a['startMs'] for a, b in zip(frames, frames[1:])]
    check(bool(gaps) and min(gaps) >= 0 and median(gaps) <= 40 and max(gaps) <= 150, 'desktop sampling too coarse/nonmonotonic')
    stable = [frame for frame in frames if not frame['geometryRace'] and frame['startMs'] >= begin and frame['endMs'] <= end]
    moving = [frame for frame in frames if frame.get('motionPhase') == 'moving']
    held = [frame for frame in frames if frame.get('motionPhase') == 'hold']
    post = [frame for frame in frames if frame.get('motionPhase') == 'postRelease']
    check(len(stable) >= 10 and len(moving) >= 30 and bool(held), 'insufficient stable/moving/held evidence')
    check(len(post) >= 2 and frames[-1]['endMs'] >= button_up + 200 and not frames[-1]['geometryRace'] and
          rect(frames[-1]['after'], 'last.after') == before and after == before, 'post-release observation incomplete')
    messages = case.get('messages', {})
    check(messages.get('WM_ENTERSIZEMOVE') == 1 and messages.get('WM_EXITSIZEMOVE') == 1 and
          messages.get('WM_SIZE', 0) >= 10 and case.get('liveResizePaint', 0) >= 1, 'real modal resize/live paint not confirmed')
    return dict(profile='slow' if slow else 'fast', passed=not errors, errors=errors, trajectorySteps=len(steps),
                expectedSteps=expected['totalSteps'], measuredAverageSpeed=speed, minimumAverageSpeed=expected['minimumAverageSpeed'],
                stableMotionFrames=len(stable), movingFrames=len(moving), holdFrames=len(held), postReleaseFrames=len(post),
                medianStartGapMs=median(gaps) if gaps else None, maxStartGapMs=max(gaps) if gaps else None)


def analyze_case(inputs, path, case, reference):
    require(case.get('schemaVersion') == 2, 'case must use schemaVersion 2')
    require(case.get('name') == path.stem, 'case name differs from JSON filename')
    capture, width, height, stride = layout(case.get('capture'), 'capture')
    require(case['capture'].get('masked') is False and case['capture'].get('method') == 'BitBlt', 'capture must be unmasked desktop BitBlt')
    guard = integer(case['capture'].get('guard'), 'capture.guard', 8, 64)
    pixels = case.get('pixels')
    require(isinstance(pixels, dict), 'missing pixel metadata')
    for key, expected in dict(nearBlackMaxChannel=8, solidSquare=8, thinWidth=2, longSide=24).items():
        require(pixels.get(key) == expected, 'original threshold changed: ' + key)
    radius = integer(pixels.get('radiusPixels'), 'radiusPixels', 1, 96)
    baseline, frames = pixels.get('baseline'), case.get('frames')
    require(isinstance(baseline, dict) and isinstance(frames, list) and frames, 'missing baseline/frames')
    metadata = [baseline, *frames]
    previous_end = -1
    for index, frame in enumerate(metadata, -1):
        require(isinstance(frame, dict) and frame.get('index') == index, 'frame indices differ')
        bounds_before, bounds_after = rect(frame.get('before'), 'frame.before'), rect(frame.get('after'), 'frame.after')
        require(contains(capture, bounds_before) and contains(capture, bounds_after), 'frame outer rect leaves complete raw capture')
        start = integer(frame.get('startMs'), 'frame.startMs', 0)
        end = integer(frame.get('endMs'), 'frame.endMs', start)
        require(start >= previous_end or index == 0, 'capture intervals overlap or move backwards')
        previous_end = end
        before_size, after_size = integer(frame.get('sizeBefore'), 'frame.sizeBefore', 0), integer(frame.get('sizeAfter'), 'frame.sizeAfter', 0)
        require(type(frame.get('geometryRace')) is bool and frame['geometryRace'] == (bounds_before != bounds_after or before_size != after_size), 'geometry-race evidence differs')
    motion = validate_motion(case, frames)
    background = verify_references(inputs, reference, capture, RGB, 0)
    files = case.get('files')
    require(isinstance(files, dict) and isinstance(files.get('archive'), str), 'missing raw archive metadata')
    archive_path = (path.parent / files['archive']).resolve()
    archive = inputs.read(archive_path, files.get('archiveSha256'))
    natives = read_frames(archive, width, height, stride, len(metadata))
    full_mask = [row_bits(0, width, width)] * height
    history = [0] * height
    previous = [0] * height
    results, candidates, totals = [], [], Counter()
    for native, frame in zip(natives, metadata):
        before, after = rect(frame['before'], 'frame.before'), rect(frame['after'], 'frame.after')
        endpoints = union(rectangle_rows(before, capture), rectangle_rows(after, capture))
        expanded = union(*(rectangle_rows((b[0] - 1, b[1] - 1, b[2] + 1, b[3] + 1), capture) for b in (before, after)))
        cut_before = rounded_exterior(before, capture, radius)
        cut_after = rounded_exterior(after, capture, radius)
        # A pixel can be a cut corner only when neither endpoint's nominal
        # rounded window could occupy it. Outside a rect is outside its model.
        nominal_before = subtract(rectangle_rows(before, capture), cut_before)
        nominal_after = subtract(rectangle_rows(after, capture), cut_after)
        cut = subtract(endpoints, union(nominal_before, nominal_after))
        black = black_rows(native, width, height, stride)
        masks = dict(fullCapture=full_mask, currentModeledCutCorners=cut,
                     previousRectReleased=subtract(previous, endpoints),
                     historicalRectReleased=subtract(history, endpoints),
                     historicalRectReleasedBeyondOnePixelBoundary=subtract(history, expanded))
        corner_records, corner_masks = [], []
        for endpoint, bounds in (('before', before), ('after', after)):
            for label, box in corner_squares(bounds, radius, guard):
                mask = rectangle_rows(box, capture)
                item = domain_stats(black, mask, capture, with_components=False)
                item.update(endpoint=endpoint, corner=label, requestedBounds=as_rect(box), captureClipped=not contains(capture, box))
                corner_records.append(item)
                corner_masks.append(mask)
        masks['fullOuterCornerSquares'] = union(*corner_masks)
        stats = {label: domain_stats(black, mask, capture) for label, mask in masks.items()}
        uncertainties = ['Endpoint geometry does not establish the presented content epoch; no atomic desktop capture claim.']
        if frame['geometryRace']:
            uncertainties.append('Geometry or WM_SIZE sequence changed within this capture; candidates remain geometrically uncertain.')
        if any(item['captureClipped'] for item in corner_records):
            uncertainties.append('At least one requested full corner square was clipped by capture bounds.')
        if not background['verified']:
            uncertainties.append('The measured clean pre/post backdrop contract failed; original desktop black cannot be excluded.')
        active = []
        for label in ('currentModeledCutCorners', 'historicalRectReleasedBeyondOnePixelBoundary'):
            value = stats[label]
            if value['nearBlackPixels']:
                item = dict(index=frame['index'], domain=label, nearBlackPixels=value['nearBlackPixels'],
                            geometryRace=frame['geometryRace'], backgroundVerified=background['verified'],
                            classification='new-near-black-over-measured-bright-backdrop' if background['verified'] else 'unresolved-original-background',
                            firstOriginalThresholdShape=value['firstOriginalThresholdShape'], components=value['components'])
                candidates.append(item)
                active.append(label)
        for label, value in stats.items():
            totals[label + '.nearBlackPixels'] += value['nearBlackPixels']
            totals[label + '.domainPixels'] += value['domainPixels']
            totals[label + '.framesWithOriginalThresholdShape'] += int(value['firstOriginalThresholdShape'] is not None)
        totals['geometryRaceFrames'] += int(frame['geometryRace'])
        results.append(dict(index=frame['index'], sourceFrame=frame, rawPixelSha256=sha(native),
                            domains=stats, cornerSquares=corner_records, candidateDomains=active, uncertainties=uncertainties))
        history = union(history, endpoints)
        previous = rectangle_rows(after, capture)
    # Exhaust the generator to validate the gzip ending even after the last
    # expected frame: zip alone would leave that check unexecuted.
    require(next(natives, None) is None, 'unexpected extra native frame')
    errors = list(motion['errors'])
    if case.get('passed') is not True or case.get('errors') != []:
        errors.append('original case did not pass its existing unchanged checks')
    if not background['verified']:
        errors.append('clean pre/post backdrop was not verified')
    if any(corner['captureClipped'] for result in results for corner in result['cornerSquares']):
        errors.append('complete outer corner square coverage was clipped')
    if not any(item['domains']['historicalRectReleasedBeyondOnePixelBoundary']['domainPixels'] for item in results):
        errors.append('no observed released-region coverage')
    if not any(not item['sourceFrame']['geometryRace'] and item['sourceFrame'].get('motionPhase') == 'moving' and
               item['domains']['currentModeledCutCorners']['domainPixels'] for item in results):
        errors.append('no stable moving cut-corner coverage')
    status = 'inconclusive' if errors else 'candidate' if candidates else 'pass'
    return dict(name=case['name'], case=path.relative_to(inputs.root).as_posix(), status=status, passed=status == 'pass',
                frameCount=len(results), originalDeclaredPassed=case.get('passed'), originalGateChanged=False,
                background=background, motion=motion, radiusPixels=radius, errors=errors,
                frames=results, totals=dict(totals), candidates=candidates,
                model=dict(kind='ideal integer rounded outer rectangle', actualWindowsRegionRetained=False,
                           exteriorArcMarginPixels=1, releasedCurrentOuterBoundaryMarginPixels=1,
                           cornerSquareOutsidePixels=guard, cornerSquareInsidePixels=radius + 2,
                           interpretation='A candidate is a measured exterior presentation difference, never a GDI/DWM/product root-cause assertion.'))


def analyze(input_folder, backdrop_file):
    inputs = Inputs(input_folder)
    require(inputs.root.is_dir(), 'input folder does not exist')
    backdrop_path = Path(backdrop_file).resolve()
    backdrop = json_bytes(inputs.read(backdrop_path), 'backdrop metadata')
    require(backdrop.get('schemaVersion') == 1 and backdrop.get('expectedRgb') == RGB and
            type(backdrop.get('channelTolerance')) is int and backdrop['channelTolerance'] == 0, 'unsupported backdrop schema/color/tolerance')
    references = backdrop.get('cases')
    require(isinstance(references, list) and references, 'backdrop cases must be a nonempty array')
    by_path = {}
    for reference in references:
        require(isinstance(reference, dict), 'backdrop case must be an object')
        path = inputs.path(reference.get('case'))
        require(path not in by_path, 'duplicate backdrop case')
        by_path[path] = reference
    discovered = {}
    for path in sorted(inputs.root.rglob('*.json')):
        if path.resolve() == backdrop_path:
            continue
        # Only schema-2 raw case objects belong to this input set. Reports and
        # progress files in the same output directory are intentionally ignored.
        value = json_bytes(inputs.read(path), path.name)
        if value.get('schemaVersion') == 2 and 'capture' in value and 'files' in value:
            discovered[path.resolve()] = value
    require(set(by_path) == set(discovered), 'backdrop case set differs from recursively discovered schema-2 raw cases')
    cases, errors = [], []
    for path, case in discovered.items():
        try:
            result = analyze_case(inputs, path, case, by_path[path])
        except (EvidenceError, OSError, TypeError, KeyError, OverflowError) as exc:
            result = dict(name=case.get('name', path.stem), case=path.relative_to(inputs.root).as_posix(),
                          status='invalid', passed=False, errors=[str(exc)], frameCount=0)
        cases.append(result)
        errors.extend(result['name'] + ': ' + message for message in result['errors'])
    after = inputs.verify_unchanged()
    statuses = {case['status'] for case in cases}
    status = next((item for item in ('invalid', 'inconclusive', 'candidate') if item in statuses), 'pass')
    return dict(schemaVersion=1, status=status, passed=status == 'pass', originalGateChanged=False,
                nearBlackMaxChannel=8, originalShapeThresholds=[list(shape) for shape in SHAPES],
                exteriorCandidateRule='Any near-black pixel in modeled cut corners or observed released history beyond the 1px current outer boundary; unchanged original shape thresholds are separately reported.',
                cases=cases, errors=errors, inputHashesBefore=inputs.hashes, inputHashesAfter=after,
                limitations=['The ideal arc model does not reconstruct actual per-frame HRGN or compositor shadow.',
                             'All geometry-race samples and their source timings are retained without retrying as later frames.',
                             'No measured pixels can establish absence between frames or reproduce another machine.',
                             'Full-capture foreground text near-black components are observations, not exterior failure candidates.'])


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', required=True, type=Path)
    parser.add_argument('--backdrop', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args(argv)
    try:
        report = analyze(args.input, args.backdrop)
    except (EvidenceError, OSError, TypeError, KeyError, OverflowError) as exc:
        report = dict(schemaVersion=1, status='invalid', passed=False, cases=[], errors=[str(exc)])
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, allow_nan=False) + '\n', encoding='utf-8')
    print(json.dumps(dict(status=report['status'], passed=report['passed'], cases=len(report['cases']),
                          frames=sum(case['frameCount'] for case in report['cases']), errors=report['errors'])))
    return 0 if report['passed'] else 2 if report['status'] == 'invalid' else 1


if __name__ == '__main__':
    sys.exit(main())
