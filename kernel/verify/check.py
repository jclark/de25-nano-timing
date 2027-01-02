#!/usr/bin/env python3
"""Run the MCTC driver contracts and host integration tests."""
import gzip
import json
import os
from pathlib import Path
import re
import resource
import shutil
import subprocess
import time

import yaml

here = Path(__file__).resolve().parent
root = here.parents[1]
driver = here.parent / 'driver'
lean = root / 'fpga/lean'
work = root / 'build/verify/driver'
work.mkdir(parents=True, exist_ok=True)
os.chdir(work)
os.environ['TMPDIR'] = str(work)
os.environ['PATH'] = str(Path.home() / '.elan/bin') + ':' + os.environ['PATH']
os.environ['LC_ALL'] = 'C'


def run(*cmd, **kwargs):
    return subprocess.run(cmd, text=True, check=True, **kwargs)


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def binding():
    schema = yaml.safe_load((driver.parent / 'binding/jclark,mctc.yaml').read_text())
    props = schema['properties']
    require(set(props) == {'compatible', 'reg', 'interrupts', 'jclark,smtg-mac'}
            and set(schema['required']) == {'compatible', 'reg', 'interrupts'}
            and schema['additionalProperties'] is False
            and props['reg']['maxItems'] == props['interrupts']['maxItems'] == 1,
            'Review binding and optional features')
    compatible = props['compatible']['const']
    require(f'.compatible = "{compatible}"' in (driver / 'mctc_platform.c').read_text(),
            'Driver match table disagrees with binding')
    smtg = (driver / 'mctc_smtg.c').read_text()
    require('of_parse_phandle(dev->of_node, "jclark,smtg-mac", 0)' in smtg
            and '0x280' in props['jclark,smtg-mac']['description'],
            'Review the SMTG resource contract')
    overlay = (root / 'board/de25-nano/overlay/mctc.dtso').read_text()
    nodes = re.findall(r'mctc@20011000\s*\{([^{}]*)\}', overlay)
    require(len(nodes) == 1, 'Missing or duplicate MCTC node')
    example = schema['examples'][0].replace('GIC_SPI', '0').replace('IRQ_TYPE_LEVEL_HIGH', '4')
    for node in (nodes[0], example):
        words = ' '.join(node.split())
        for field in (f'compatible = "{compatible}";', 'reg = <0x20011000 0x100>;',
                      'interrupts = <0 49 4>;', 'jclark,smtg-mac = <&gmac1>;'):
            require(words.count(field) == 1, f'Review overlay and binding: {field}')


def prepare():
    files = set(driver.glob('*.[ch]')) - set(driver.glob('*.mod.c'))
    expected = {'mctc_main.c', 'mctc_compat.h', 'mctc_pci.c', 'mctc_platform.c', 'mctc_smtg.c',
                'mctc_smtg.h', 'mctc_core.h', 'mctc_time.h', 'mctc_event.h'}
    require({p.name for p in files} == expected, 'Review driver source coverage')
    require((driver / 'Kbuild').read_text().split() == """
        obj-m := ptp_jclark_mctc_core.o
        ptp_jclark_mctc_core-y := mctc_main.o
        ifeq ($(MCTC_PCI),y)
        obj-m += ptp_jclark_mctc_pci.o
        ptp_jclark_mctc_pci-y := mctc_pci.o
        else
        obj-m += ptp_jclark_mctc.o
        ptp_jclark_mctc-y := mctc_platform.o
        ptp_jclark_mctc-$(CONFIG_ARM_ARCH_TIMER) += mctc_smtg.o
        endif""".split(), 'Review Kbuild')
    for path in files:
        source = path.read_text()
        guards = re.findall(r'^\s*#\s*(if.*|elif.*)', source, re.M)
        allowed = ['ifndef ' + path.name.upper().replace('.', '_')] if path.suffix == '.h' else []
        if path.name == 'mctc_compat.h':
            allowed.extend(['if LINUX_VERSION_CODE < KERNEL_VERSION(6, 19, 0)',
                            'if LINUX_VERSION_CODE < KERNEL_VERSION(7, 2, 0)'])
        if path.name == 'mctc_time.h':
            allowed.append('ifdef MCTC_LONG_DIV')
        if path.name in ('mctc_main.c', 'mctc_time.h'):
            allowed.append('ifdef PTP_TIMESTAMP_FRAC')
        if path.name == 'mctc_smtg.h':
            allowed.append('ifdef CONFIG_ARM_ARCH_TIMER')
        require(guards == allowed, f'Review conditional code in {path.name}')
        # Preserve line numbers, includes of production headers and every C definition.
        Path(path.name).write_text(re.sub(r'^#include <[^>]+>$', '', source, flags=re.M))
    with open('contract.h', 'w') as out:
        run('lake', 'env', 'lean', '-DwarningAsError=true', '--run', 'DriverContract.lean',
            cwd=lean, stdout=out)


def host(frac, timer):
    name = ('frac' if frac else 'stock') + ('-arm' if timer else '-generic')
    flags = (['-DFRACTIONAL'] if frac else []) + (['-DCONFIG_ARM_ARCH_TIMER'] if timer else [])
    Path(name + '-host.gcda').unlink(missing_ok=True)
    run('gcc', '-O0', '-g', '-Wall', '-Werror', '-Wno-unused-function',
        '-fsanitize=address,undefined', '-fno-sanitize-recover=all', '--coverage',
        *flags, '-I.', here / 'host.c', '-o', name)
    run('./' + name)
    run('gcov', '-j', name + '-host.gcno', stdout=subprocess.DEVNULL)
    with gzip.open(name + '-host.gcov.json.gz') as f:
        units = json.load(f)['files']
    functions = {}
    for unit in units:
        path = Path(unit['file'])
        if path.name.startswith('mctc_'):
            functions.update({f['name']: f['execution_count'] for f in unit['functions']})
    expected = set()
    declared = set()
    for line in (here / 'functions').read_text().splitlines():
        block, *names = line.split()
        declared.update(names)
        if timer or block != 'hub':
            expected.update(names)
    if not timer:
        declared -= {n for n in declared if n.startswith('mctc_hub_')}
    require(set(functions) == declared, f'{name} definitions changed: {set(functions) ^ declared}')
    called = {n for n, count in functions.items() if count}
    require(called == expected, f'{name} function coverage changed: {called ^ expected}')
    print(f'{name} executed {len(called)} production functions', flush=True)
    return name


def direct_irq_calls(code):
    # CBMC considers every callback of the same arity, including the IRQ
    # handler itself. Prove the target at each call before calling it directly.
    pattern = r'mctc->control->set_enabled\(mctc->control, (true|false)\);'
    require(re.findall(pattern, code) == ['true', 'false', 'false'],
            'Review interrupt control calls')
    return re.sub(pattern, r'do { assert(mctc->control->set_enabled == set_enabled); '
                  r'set_enabled(mctc->control, \1); } while (0);', code)


def prove(job):
    name, _, variant = job.partition('-')
    flags = ['-DFRACTIONAL'] if variant == 'frac' else []
    if name in ('interrupt', 'discovery', 'shutdown'):
        flags.append('-Iirq')
    if name == 'mdio':
        flags.append('-DCONFIG_ARM_ARCH_TIMER')
    if name in ('cross', 'crosscycles'):
        flags.append('-Icross')
    if variant == 'mutant':
        flags.extend(['-Imutant', '-DTIMEOUT_WITNESS'])
    log = work / (job + '.log')
    start = time.monotonic()
    with log.open('w') as out:
        result = subprocess.run([cbmc, *flags, '-I.', '--drop-unused-functions',
                                 '--unwind', '10', '--unwinding-assertions', '--trace',
                                 '--stop-on-fail', '--function', name, here / 'proof.c'],
                                stdout=out, stderr=subprocess.STDOUT, timeout=180)
    output = log.read_text()
    if variant == 'mutant':
        ok = (result.returncode == 10 and 'VERIFICATION FAILED' in output
              and re.search(r'\bch=31u?\b', output) and 'action=/*enum*/BUSY' in output
              and re.search(r'Violated property:.*function writel .*?assertion pos < length',
                            output, re.S))
    else:
        ok = (result.returncode == 0 and 'VERIFICATION SUCCESSFUL' in output
              and f'[{name}.assertion.' in output and 'WARNING' not in output)
    require(ok, f'{job} unexpected result, see {log}\n{output[-800:]}')
    print(f'{job} {"detected" if variant == "mutant" else "passed"} '
          f'in {time.monotonic()-start:.1f}s', flush=True)


def mutate():
    # Deliberately weaken calibration exclusion on one channel outside replay's device.
    guard = 'if ((mctc->calibrating & BIT(ch)) ||\n\t\t    ((cal & MCTC_CAL_BUSY)'
    code = Path('mctc_main.c').read_text()
    require(code.count(guard) == 1, 'Review BUSY mutation site')
    Path('mutant').mkdir(exist_ok=True)
    replaced = guard.replace('(cal & MCTC_CAL_BUSY)', '(ch != 31 && (cal & MCTC_CAL_BUSY))')
    Path('mutant/mctc_main.c').write_text(code.replace(guard, replaced, 1))

    # Compare the same mutation with the existing trace checker. Keep its
    # input files and all its generated outputs separate from normal replay.
    experiment = work / 'experiment'
    copy = experiment / 'kernel/driver'
    sim = experiment / 'fpga/sim'
    copy.mkdir(parents=True, exist_ok=True)
    sim.mkdir(parents=True, exist_ok=True)
    for file in driver.glob('mctc*.[ch]'):
        shutil.copy(file, copy)
    main = copy / 'mctc_main.c'
    main.write_text(main.read_text().replace(guard, replaced, 1))
    for file in ('driver.c', 'driver.py'):
        shutil.copy(root / 'fpga/sim' / file, sim)
    for file in ('layout', 'driver.rows'):
        shutil.copy(work.parent / 'replay' / file, experiment)
    print('Replay with the channel 31 defect:', flush=True)
    run('python3', sim / 'driver.py', experiment / 'driver.rows')


if __name__ == '__main__':
    cbmc = shutil.which('cbmc')
    require(cbmc, 'Install CBMC 6')
    run(cbmc, '--version')
    binding()
    prepare()
    builds = [host(frac, timer) for frac in (False, True) for timer in (False, True)]
    require(sorted(builds) == ['frac-arm', 'frac-generic', 'stock-arm', 'stock-generic'],
            'Review driver host variants')
    mutate()
    code = Path('mctc_main.c').read_text()
    Path('irq').mkdir(exist_ok=True)
    Path('irq/mctc_main.c').write_text(direct_irq_calls(code))
    # Model GCC cleanup on the one jump out of a scoped guard. The host
    # build uses the untouched goto and GCC's own cleanup implementation.
    require(code.count('goto retry;') == 1, 'Review scoped guard cleanup on retry')
    Path('cross').mkdir(exist_ok=True)
    Path('cross/mctc_main.c').write_text(code.replace(
        'goto retry;', 'do { release(g); goto retry; } while (0);'))
    jobs = ['measurement', 'source', 'enable', 'calibration', 'pop', 'interrupt', 'interrupt-frac', 'missed',
            'timestamp', 'timestamp-frac', 'snapshot', 'cycles', 'adjust', 'request', 'disarm',
            'discovery', 'mdio', 'cross', 'crosscycles', 'pulse', 'shutdown', 'enable-mutant']
    entries = set(re.findall(r'^void (\w+)\(void\)\n\{', (here / 'proof.c').read_text(), re.M))
    # Every entry needs its ordinary run, even those with another variant.
    required = entries | {'interrupt-frac', 'timestamp-frac', 'enable-mutant'}
    require(sorted(jobs) == sorted(required),
            f'Review CBMC jobs and variants: {sorted(required ^ set(jobs))}')
    # Limit solver memory after the sanitizer builds, which reserve a large
    # virtual address range. Respect any tighter inherited limit.
    soft, hard = resource.getrlimit(resource.RLIMIT_AS)
    limit = 2 * 1024**3
    if soft == resource.RLIM_INFINITY or soft > limit:
        resource.setrlimit(resource.RLIMIT_AS, (limit, hard))
    for job in jobs:
        prove(job)
