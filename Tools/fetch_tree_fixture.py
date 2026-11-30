"""Fetch a pinned CC0 tree fixture without overwriting user files."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', required=True)
    parser.add_argument('--manifest', default=str(Path(__file__).with_name('tree_small_02_source.json')),
                        help='source manifest (default: Tree Small 02)')
    args = parser.parse_args()
    output = Path(args.out).resolve()
    output.mkdir(parents=True, exist_ok=True)
    manifest = json.loads(Path(args.manifest).read_text())
    for item in manifest['files']:
        target = (output / item['path']).resolve()
        if output not in target.parents:
            raise ValueError('fixture path escapes output directory')
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.exists():
            if target.stat().st_size != item['size'] or digest(target) != item['sha256']:
                raise ValueError(f'existing file does not match fixture; refusing to overwrite: {target}')
        else:
            with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
                download = Path(tmp) / 'download'
                subprocess.run(['curl', '-fLsS', '--output', str(download), item['url']], check=True)
                if download.stat().st_size != item['size'] or digest(download) != item['sha256']:
                    raise ValueError(f'download checksum mismatch: {item["path"]}')
                # link fails rather than overwriting if another writer won a race.
                os.link(download, target)
        print('VERIFIED', item['path'], flush=True)


if __name__ == '__main__':
    main()
