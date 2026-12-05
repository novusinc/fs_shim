# OPFS harness

Pages that compare two versions of the OPFS file system (`fileSystemOpfsWeb`) in real browsers: what it does, how it behaves
when writers and readers collide, how long it takes and how much memory it uses. They are run by hand, not by the tests or CI.
The runner drives the browsers of a Mac.

## Build

From any folder, with `DART` naming the `dart` to use (default: the one on the path):

```sh
fs_browser/tool/harness/build.sh <out folder> [--wasm] [dart compile flags]
```

Each `main_*.dart` becomes a page in `<out folder>/<name>`. `-DBIG_MIB=32` sets the size of the largest benchmark rows (256 by
default), `-DMEMORY_MIB=1024` that of the memory page (256), `-DCHUNK_KIB=32` the size of the chunks it writes (256),
`-DSINKS=1000` the files the `many` page holds open (4,000) and `-DROUNDS=100` the rounds of the `stress` page (300). `-DONLY='part of a name;another'` and `-DROUNDS=15` measure
some benchmark rows again, with more rounds. To compare with another version, copy this folder into a checkout
of it and build there.

## Run

```sh
python3 fs_browser/tool/harness/run.py <chrome|firefox|safari> <out folder>/<name> <result file> [time limit in seconds]
```

| Page | What it prints |
| --- | --- |
| `probe` | `PROBE \| situation \| what happened`: compare two versions line by line |
| `race`, `hard`, `readrace`, `whole` | calls that failed, and wrong results, when writers and readers of one file collide |
| `tabs` | the same for two page contexts writing one file |
| `bench` | `BENCH \| operation \| median milliseconds` |
| `memory` | marks phases; the runner reports the peak memory footprint of each over a baseline taken just before it |
| `reread` | memory reading a large file in a page loaded after it was written, so nothing the writing left is counted |
| `many` | the same for thousands of files open at once, a few bytes given to each |
| `stress` | many writes at once in pieces of every size, some given up, the worker stopped now and then: `ERROR` and `STALL` lines for anything wrong |

## What the runner keeps clean

Chrome and Firefox run headless on a throwaway profile, and the runner removes what they leave in the temporary folder. It
reports a copy of Chrome or a `FileSystemWritableStream*` file that appeared.

**Safari** is your own browser. WebKit keeps a copy on disk of every file written with `createWritable`, so the runner makes
that call fail there: run only versions that do not use it. Keep large rows small (`-DBIG_MIB=32`): files go into your Safari
profile. The page closes its own tab.
