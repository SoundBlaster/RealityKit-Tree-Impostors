"""Summarize Metal HUD frame intervals inside a completed flight benchmark.

The HUD emits blocks of frames. Discard the first and last blocks after the
measurement markers because they may straddle warmup or the termination edge.
"""
import argparse
import json
import math
import statistics


def percentile(values, fraction):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(fraction * len(ordered)) - 1)]


def analyze(lines):
    blocks = []
    begun = False
    ended = False
    benchmark = None
    for line in lines:
        if 'FLIGHT_MEASUREMENT_BEGIN ' in line:
            if begun:
                raise ValueError('duplicate flight begin marker')
            begun = True
        elif 'FLIGHT_MEASUREMENT_END ' in line:
            if not begun or ended:
                raise ValueError('invalid flight end marker')
            ended = True
        elif 'BENCHMARK_JSON ' in line:
            benchmark = json.loads(line.split('BENCHMARK_JSON ', 1)[1])
        elif begun and not ended and 'metal-HUD:' in line:
            fields = line.split('metal-HUD:', 1)[1].strip().split(',')
            if len(fields) < 5 or (len(fields) - 3) % 2:
                raise ValueError('invalid Metal HUD sample block')
            start = int(fields[0])
            numbers = [float(value) for value in fields[3:]]
            blocks.append([(start + i // 2, numbers[i], numbers[i + 1])
                           for i in range(0, len(numbers), 2)])
    if not begun or not ended or benchmark is None or benchmark.get('mode') != 'flight':
        raise ValueError('completed flight markers and benchmark result required')
    if len(blocks) < 3:
        raise ValueError('not enough HUD blocks after excluding measurement edges')
    # HUD's first-frame counter is occasionally off by one between adjacent
    # blocks. Preserve the samples rather than assuming an overlap is a true
    # duplicate, and report counter discontinuities for the reader to assess.
    intervals, gpu_times = [], []
    counter_overlaps = counter_gaps = 0
    previous_start = previous_count = None
    for block in blocks[1:-1]:
        first = block[0][0]
        if previous_start is not None:
            if first <= previous_start:
                raise ValueError('non-increasing Metal HUD block counter')
            difference = first - (previous_start + previous_count)
            counter_overlaps += max(-difference, 0)
            counter_gaps += max(difference, 0)
        previous_start, previous_count = first, len(block)
        for _, interval, gpu in block:
            if not math.isfinite(interval) or not math.isfinite(gpu) or interval <= 0 or gpu <= 0:
                continue
            intervals.append(interval)
            gpu_times.append(gpu)
    if not intervals:
        raise ValueError('no valid interior frames')
    def summary(values):
        return {'meanMs': statistics.fmean(values), 'medianMs': statistics.median(values),
                'p95Ms': percentile(values, .95), 'p99Ms': percentile(values, .99)}
    return {'benchmark': benchmark, 'hudBlocksWithinMarkers': len(blocks),
            'hudBlocksUsed': len(blocks) - 2, 'hudFrames': len(intervals),
            'hudCapturedSeconds': sum(intervals) / 1000,
            'hudCoverageFraction': sum(intervals) / (1000 * benchmark['measurementSeconds']),
            'counterOverlapEstimate': counter_overlaps, 'counterGapEstimate': counter_gaps,
            'hudFps': 1000 * len(intervals) / sum(intervals),
            'presentInterval': summary(intervals), 'gpuTime': summary(gpu_times),
            'framesOver16_67ms': sum(value > 1000 / 60 for value in intervals),
            'framesOver33_33ms': sum(value > 1000 / 30 for value in intervals)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('log', nargs='+')
    args = parser.parse_args()
    result = {}
    for path in args.log:
        with open(path, encoding='utf-8', errors='replace') as file:
            result[path] = analyze(file)
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
