#!/usr/bin/env python3
"""Check the formal task inventory and run every listed task unless --list is given."""
import argparse
import json
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
OUT = HERE.parents[1] / 'build/formal'
PAIR = {'prove': 'prove', 'cover': 'cover'}
JOBS = {
    'axi': {f'{mode}{width}': mode for width in (8, 10) for mode in PAIR} | {'core': 'cover'},
    'decode': PAIR,
    'msi': PAIR,
    'pcie': PAIR,
    'serial': PAIR,
    'event': {f'{mode}_{width}': mode for width in range(1, 17) for mode in PAIR},
    'arbiter': PAIR,
    'cal': PAIR,
    'tsclk': PAIR | {'bmc': 'bmc'},
    'ts10m': PAIR | {'bmc': 'bmc'},
    'pout': {'bmc': 'bmc', 'cover': 'cover'},
}


def inventory(root):
    for suffix in ('.sby', '_fv.sv'):
        found = {p.name.removesuffix(suffix) for p in root.glob('*' + suffix)}
        if found != JOBS.keys():
            raise SystemExit(f'check formal {suffix} inventory: {sorted(found ^ JOBS.keys())}')
    for job, expected in JOBS.items():
        tasks = json.loads(subprocess.check_output(['sby', '--dumptaskinfo', job + '.sby'], cwd=root))
        modes = {task: info['mode'] for task, info in tasks.items()}
        if modes != expected:
            raise SystemExit(f'{job}: check tasks and modes {sorted(modes.items() ^ expected.items())}')
        for task, info in tasks.items():
            script = info['script']
            if f'prep -top {job}_fv' not in script:
                raise SystemExit(f'{job} {task}: wrong harness')
            if job == 'event':
                width = task.split('_')[1]
                if not any(f' BIN_W={width} ' in line for line in script):
                    raise SystemExit(f'{job} {task}: wrong event width')
        print(f'{job}: {" ".join(tasks)}', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--list', action='store_true', help='check the inventory without running proofs')
    args = parser.parse_args()
    inventory(HERE)
    if not args.list:
        OUT.mkdir(parents=True, exist_ok=True)
        for job, tasks in JOBS.items():
            subprocess.run(['sby', '-f', '--prefix', OUT / job, job + '.sby', *tasks], cwd=HERE, check=True)


if __name__ == '__main__':
    main()
