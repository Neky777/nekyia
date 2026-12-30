"""Render the interactive design study with the shipped galaxy."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'scripts'))
from overview import build

if __name__ == '__main__':
    out = root / 'build/prism54'
    out.mkdir(exist_ok=True, parents=True)
    for page in ('overview','welcome'):
        build(out / (page + '.html'), page)
